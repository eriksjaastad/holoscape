import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
import ZIPFoundation
@testable import Holoscape

@MainActor
final class SkinLibraryServiceTests: XCTestCase {
    private var root: URL!
    private var engine: SkinEngine!
    private var library: SkinLibraryService!

    override func setUp() async throws {
        try await super.setUp()
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("holoscape-skin-library-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        engine = SkinEngine(skinsDirectoryOverride: root, bundledSkinsDirectoryOverride: root.appendingPathComponent("bundle"))
        library = SkinLibraryService(engine: engine)
    }

    override func tearDown() async throws {
        if FileManager.default.fileExists(atPath: root.path) {
            try FileManager.default.removeItem(at: root)
        }
        try await super.tearDown()
    }

    func testStarterCreationIsDiscoverableAndLoadable() throws {
        let url = try library.create(name: "Aurora")
        XCTAssertEqual(url.lastPathComponent, "Aurora")
        XCTAssertTrue(engine.availableSkins().contains("Aurora"))
        XCTAssertEqual(engine.loadSkin(named: "Aurora")?.name, "Aurora")
        XCTAssertTrue(library.isUserManaged(name: "Aurora"))
        let manifest = try XCTUnwrap(engine.loadSkin(named: "Aurora"))
        XCTAssertEqual(manifest.surfaces?[SurfaceKey.settingsPanel.rawValue]?.corner, .uniform(14))
        XCTAssertEqual(manifest.surfaces?[SurfaceKey.inputBoxField.rawValue]?.font?.family, "SF Pro")
        XCTAssertEqual(manifest.surfaces?[SurfaceKey.inputBoxField.rawValue]?.font?.size, 14)
    }

    func testStarterSkinResolvesSFProThroughProductionPipeline() throws {
        _ = try library.create(name: "Aurora")
        let loaded = try engine.loadComposite(named: "Aurora")
        defer { engine.unregisterFonts(loaded.fonts) }
        let context = SkinContext(
            surfaces: try XCTUnwrap(loaded.surfaces),
            reactive: ReactiveUniformSnapshot(),
            fontRegistry: loaded.fonts.fonts
        )

        let regular = try XCTUnwrap(context.resolvedFont(for: .inputBoxField))
        let medium = try XCTUnwrap(context.resolvedFont(for: .sessionLauncherRow))
        let semibold = try XCTUnwrap(context.resolvedFont(for: .tabBarTabActive))
        let manager = NSFontManager.shared

        XCTAssertFalse(manager.traits(of: regular).contains(.fixedPitchFontMask))
        XCTAssertEqual(regular.fontName, NSFont.systemFont(ofSize: 14, weight: .regular).fontName)
        XCTAssertEqual(manager.weight(of: medium), manager.weight(of: NSFont.systemFont(ofSize: 13, weight: .medium)))
        XCTAssertEqual(manager.weight(of: semibold), manager.weight(of: NSFont.systemFont(ofSize: 13, weight: .semibold)))
    }

    func testDuplicateCopiesAndRenamesManifest() throws {
        _ = try library.create(name: "Source")
        let duplicate = try library.create(name: "Copy", from: .existing("Source"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: duplicate.appendingPathComponent("skin.json").path))
        XCTAssertEqual(engine.loadSkin(named: "Copy")?.name, "Copy")
    }

    func testNameValidationAndCaseInsensitiveCollision() throws {
        for invalid in ["", " ", "Default", "../escape", "a/b", "a\\b", "bad\nname"] {
            XCTAssertThrowsError(try library.create(name: invalid)) { error in
                XCTAssertEqual(error as? SkinLibraryError, .invalidName(invalid))
            }
        }
        _ = try library.create(name: "Aurora")
        XCTAssertThrowsError(try library.create(name: "aUrOrA")) { error in
            XCTAssertEqual(error as? SkinLibraryError, .duplicateName("aUrOrA"))
        }
    }

    func testInvalidSourceLeavesNoDestination() throws {
        XCTAssertThrowsError(try library.create(name: "Copy", from: .existing("Missing"))) { error in
            XCTAssertEqual(error as? SkinLibraryError, .sourceMissing("Missing"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Copy").path))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .contains { $0.lastPathComponent.hasPrefix(".Copy.staging-") })
    }

    func testMalformedSourceIsRejectedWithoutCreatingDestination() throws {
        let source = root.appendingPathComponent("Broken")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: source.appendingPathComponent("skin.json"))

        XCTAssertThrowsError(try library.create(name: "Copy", from: .existing("Broken"))) { error in
            XCTAssertEqual(error as? SkinLibraryError, .invalidSource("Broken"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Copy").path))
    }

    func testDuplicateRejectsRootSymlinkEscapingApprovedRoots() throws {
        let outside = root.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString)")
        let outsideSkin = outside.appendingPathComponent("Source")
        try FileManager.default.createDirectory(at: outsideSkin, withIntermediateDirectories: true)
        try Data(#"{"name":"Source","version":"2.0"}"#.utf8).write(to: outsideSkin.appendingPathComponent("skin.json"))
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("Source"),
            withDestinationURL: outsideSkin
        )
        defer {
            do { try FileManager.default.removeItem(at: outside) }
            catch { XCTFail("Failed to clean outside fixture: \(error)") }
        }

        XCTAssertThrowsError(try library.create(name: "Copy", from: .existing("Source"))) { error in
            XCTAssertEqual(error as? SkinLibraryError, .unsafePath("Source"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Copy").path))
    }

    func testDuplicateRejectsDescendantSymlinkWithoutCopyingOutsideFile() throws {
        let source = root.appendingPathComponent("Source")
        let outside = root.deletingLastPathComponent().appendingPathComponent("outside-file-\(UUID().uuidString).txt")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data(#"{"name":"Source","version":"2.0"}"#.utf8).write(to: source.appendingPathComponent("skin.json"))
        try Data("secret".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: source.appendingPathComponent("secret.txt"),
            withDestinationURL: outside
        )
        defer {
            do { try FileManager.default.removeItem(at: outside) }
            catch { XCTFail("Failed to clean outside fixture: \(error)") }
        }

        XCTAssertThrowsError(try library.create(name: "Copy", from: .existing("Source"))) { error in
            XCTAssertEqual(error as? SkinLibraryError, .invalidSource("Source"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Copy/secret.txt").path))
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "secret")
    }

    func testDecodableManifestWithEscapingImagePathFailsCompleteValidationAndCleansStaging() throws {
        let source = root.appendingPathComponent("Source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let manifest = """
        {"name":"Source","version":"2.0","surfaces":{"window.background":{"fill":{"kind":"image","path":"../outside.png","tile":"stretch"}}}}
        """
        try Data(manifest.utf8).write(to: source.appendingPathComponent("skin.json"))

        XCTAssertThrowsError(try library.create(name: "Copy", from: .existing("Source"))) { error in
            guard case .validationFailure = error as? SkinLibraryError else {
                return XCTFail("Expected validationFailure, got \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Copy").path))
        let entries = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        XCTAssertFalse(entries.contains { $0.lastPathComponent.hasPrefix(".Copy.staging-") })
    }

    func testExistingFilesystemEntryIsNeverOverwritten() throws {
        let occupied = root.appendingPathComponent("Occupied")
        try Data("keep".utf8).write(to: occupied)

        XCTAssertThrowsError(try library.create(name: "Occupied")) { error in
            XCTAssertEqual(error as? SkinLibraryError, .duplicateName("Occupied"))
        }
        XCTAssertEqual(try String(contentsOf: occupied, encoding: .utf8), "keep")
    }

    func testDeleteRefusesDefaultBundledAndActive() throws {
        _ = try library.create(name: "Owned")
        XCTAssertThrowsError(try library.delete(name: "Owned", activeSkinName: "Owned")) { error in
            XCTAssertEqual(error as? SkinLibraryError, .activeSkin("Owned"))
        }
        XCTAssertTrue(library.isUserManaged(name: "Owned"))
        XCTAssertThrowsError(try library.delete(name: "Default", activeSkinName: nil))
        XCTAssertThrowsError(try library.delete(name: "Bundled", activeSkinName: nil))
        try library.delete(name: "Owned", activeSkinName: nil)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Owned").path))
    }

    func testManagementRefusesUserSkinRootSymlinkEvenWhenItStaysInsideLibrary() throws {
        let target = try library.create(name: "Target")
        let alias = root.appendingPathComponent("Alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: target)

        XCTAssertFalse(library.isUserManaged(name: "Alias"))
        XCTAssertThrowsError(try library.revealURL(for: "Alias")) { error in
            XCTAssertEqual(error as? SkinLibraryError, .unsafePath("Alias"))
        }
        XCTAssertThrowsError(try library.delete(name: "Alias", activeSkinName: nil)) { error in
            XCTAssertEqual(error as? SkinLibraryError, .unsafePath("Alias"))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.appendingPathComponent("skin.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: alias.path))
    }

    func testRevealReturnsResolvedDirectory() throws {
        let created = try library.create(name: "Revealable")
        XCTAssertEqual(try library.revealURL(for: "Revealable"), created)
    }

    // MARK: - Import

    func testImportSkinDirectoryWithWindowShapeChromeAndIslandsSucceeds() throws {
        let externalRoot = root.deletingLastPathComponent().appendingPathComponent("external-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: externalRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: externalRoot) }

        let sourceDir = externalRoot.appendingPathComponent("SourceFolder")
        try writeFreeformChromeSkinDirectory(at: sourceDir, manifestName: "ImportedDeck")

        let importedName = try library.importSkin(from: sourceDir)
        XCTAssertEqual(importedName, "ImportedDeck")
        XCTAssertTrue(library.isUserManaged(name: "ImportedDeck"))

        let loaded = try engine.loadComposite(named: "ImportedDeck")
        defer { engine.unregisterFonts(loaded.fonts) }
        XCTAssertNotNil(loaded.chrome)
        XCTAssertEqual(loaded.layout?.islands?.channels.rect.width, 230)
        XCTAssertEqual(loaded.layout?.islands?.screen.rect.width, 520)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .contains { $0.lastPathComponent.hasPrefix(".import.staging-") })
    }

    func testImportSkinArchiveNormalizesFinderWrapperAndResolvesNameFallback() throws {
        let externalRoot = root.deletingLastPathComponent().appendingPathComponent("archive-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: externalRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: externalRoot) }

        let tempStage = externalRoot.appendingPathComponent("WrapperSkin")
        try writeFreeformChromeSkinDirectory(at: tempStage, manifestName: nil)
        let archiveURL = externalRoot.appendingPathComponent("FinderSkin.zip")
        try writeZipArchive(at: archiveURL, entries: [
            ("__MACOSX/._WrapperSkin", Data("meta".utf8)),
            (".DS_Store", Data("ds".utf8)),
            ("WrapperSkin/.DS_Store", Data("ds".utf8)),
            ("WrapperSkin/skin.json", try Data(contentsOf: tempStage.appendingPathComponent("skin.json"))),
            ("WrapperSkin/chrome.png", try Data(contentsOf: tempStage.appendingPathComponent("chrome.png"))),
        ])

        let importedName = try library.importSkin(from: archiveURL)
        XCTAssertEqual(importedName, "FinderSkin")
        let installedDir = root.appendingPathComponent("FinderSkin")
        XCTAssertTrue(FileManager.default.fileExists(atPath: installedDir.appendingPathComponent("skin.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: installedDir.appendingPathComponent("WrapperSkin").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: installedDir.appendingPathComponent(".DS_Store").path))
        XCTAssertEqual(engine.loadSkin(named: "FinderSkin")?.name, "FinderSkin")

        XCTAssertThrowsError(try library.importSkin(from: archiveURL)) { error in
            XCTAssertEqual(error as? SkinLibraryError, .duplicateName("FinderSkin"))
        }
        let renamed = try library.importSkin(from: archiveURL, nameOverride: "FinderSkin Copy")
        XCTAssertEqual(renamed, "FinderSkin Copy")
        XCTAssertTrue(library.isUserManaged(name: "FinderSkin Copy"))
    }

    func testImportSkinRejectsSymlinkZipSlipMalformedAndInvalidIslandsWithoutLeakingStaging() throws {
        let externalRoot = root.deletingLastPathComponent().appendingPathComponent("bad-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: externalRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: externalRoot) }

        let outsideFile = externalRoot.appendingPathComponent("secret.txt")
        try Data("secret".utf8).write(to: outsideFile)

        let symlinkDir = externalRoot.appendingPathComponent("WithSymlink")
        try writeFreeformChromeSkinDirectory(at: symlinkDir, manifestName: "WithSymlink")
        try FileManager.default.createSymbolicLink(at: symlinkDir.appendingPathComponent("leak.txt"), withDestinationURL: outsideFile)
        XCTAssertThrowsError(try library.importSkin(from: symlinkDir)) { error in
            XCTAssertEqual(error as? SkinLibraryError, .invalidSource("WithSymlink"))
        }

        let rootLink = externalRoot.appendingPathComponent("RootLink")
        try FileManager.default.createSymbolicLink(at: rootLink, withDestinationURL: externalRoot)
        XCTAssertThrowsError(try library.importSkin(from: rootLink)) { error in
            XCTAssertEqual(error as? SkinLibraryError, .unsafePath("RootLink"))
        }

        let zipSlip = externalRoot.appendingPathComponent("Slip.wamp")
        try writeZipArchive(at: zipSlip, entries: [
            ("skin.json", Data(#"{"version":"4.0","name":"Slip"}"#.utf8)),
            ("../escape.txt", Data("evil".utf8)),
        ])
        XCTAssertThrowsError(try library.importSkin(from: zipSlip)) { error in
            guard case .unsafePath = error as? SkinLibraryError else {
                return XCTFail("Expected unsafePath for zip-slip, got \(error)")
            }
        }

        let noManifestZip = externalRoot.appendingPathComponent("Empty.zip")
        try writeZipArchive(at: noManifestZip, entries: [("notes.txt", Data("hi".utf8))])
        XCTAssertThrowsError(try library.importSkin(from: noManifestZip)) { error in
            XCTAssertEqual(error as? SkinLibraryError, .invalidSource("Empty.zip"))
        }

        let badIslandsDir = externalRoot.appendingPathComponent("BadIslands")
        try writeFreeformChromeSkinDirectory(at: badIslandsDir, manifestName: "BadIslands", channelsWidth: 100)
        XCTAssertThrowsError(try library.importSkin(from: badIslandsDir)) { error in
            guard case .validationFailure = error as? SkinLibraryError else {
                return XCTFail("Expected validationFailure for invalid islands, got \(error)")
            }
        }

        let entries = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        XCTAssertFalse(entries.contains { $0.lastPathComponent.hasPrefix(".import.staging-") })
    }

    // MARK: - Export

    func testExportWampAndImportRoundtripOnOrbitalHUDAndFreeformSkin() throws {
        let externalRoot = root.deletingLastPathComponent().appendingPathComponent("export-roundtrip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: externalRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: externalRoot) }

        let bundledEngine = SkinEngine(skinsDirectoryOverride: root.appendingPathComponent("bundled-roundtrip"))
        let bundledLibrary = SkinLibraryService(engine: bundledEngine)
        let orbitalWamp = externalRoot.appendingPathComponent("OrbitalHUD.wamp")
        try bundledLibrary.exportWamp(name: "OrbitalHUD", to: orbitalWamp)
        // Exporting again atomically replaces the existing file without leaving staging files.
        try bundledLibrary.exportWamp(name: "OrbitalHUD", to: orbitalWamp)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(at: externalRoot, includingPropertiesForKeys: nil)
            .contains { $0.lastPathComponent.hasPrefix(".") && $0.lastPathComponent.contains(".staging-") })

        let originalOrbital = try bundledEngine.loadComposite(named: "OrbitalHUD")
        defer { bundledEngine.unregisterFonts(originalOrbital.fonts) }
        let importedOrbitalName = try bundledLibrary.importSkin(from: orbitalWamp, nameOverride: "OrbitalHUD Imported")
        XCTAssertEqual(importedOrbitalName, "OrbitalHUD Imported")
        let orbitalLoaded = try bundledEngine.loadComposite(named: "OrbitalHUD Imported")
        defer { bundledEngine.unregisterFonts(orbitalLoaded.fonts) }
        XCTAssertEqual(orbitalLoaded.chrome, originalOrbital.chrome)
        XCTAssertEqual(orbitalLoaded.layout?.islands, originalOrbital.layout?.islands)
        XCTAssertEqual(Set(orbitalLoaded.images.keys), Set(originalOrbital.images.keys))
        XCTAssertNotNil(orbitalLoaded.images["assets/plasma-spark.png"])
        XCTAssertNotNil(orbitalLoaded.images["assets/orbital-radar.png"])

        let sourceDir = root.appendingPathComponent("FreeformUser")
        try writeFreeformChromeSkinDirectory(at: sourceDir, manifestName: "FreeformUser")
        let freeformWamp = externalRoot.appendingPathComponent("FreeformUser.wamp")
        try library.exportWamp(name: "FreeformUser", to: freeformWamp)
        let importedUser = try library.importSkin(from: freeformWamp, nameOverride: "FreeformUser Roundtrip")
        let roundtripLoaded = try engine.loadComposite(named: importedUser)
        defer { engine.unregisterFonts(roundtripLoaded.fonts) }
        XCTAssertNotNil(roundtripLoaded.chrome)
        XCTAssertEqual(roundtripLoaded.layout?.islands?.screen.rect.width, 520)

        XCTAssertThrowsError(try library.exportWamp(name: "Default", to: externalRoot.appendingPathComponent("Default.wamp"))) { error in
            XCTAssertEqual(error as? SkinLibraryError, .invalidSource("Default"))
        }
        XCTAssertThrowsError(try library.exportWamp(name: "../Escape", to: externalRoot.appendingPathComponent("Bad.wamp"))) { error in
            XCTAssertEqual(error as? SkinLibraryError, .invalidSource("../Escape"))
        }
        XCTAssertThrowsError(try library.exportWamp(name: "MissingSkin", to: externalRoot.appendingPathComponent("Missing.wamp"))) { error in
            XCTAssertEqual(error as? SkinLibraryError, .sourceMissing("MissingSkin"))
        }
        let alias = root.appendingPathComponent("AliasExport")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: sourceDir)
        XCTAssertThrowsError(try library.exportWamp(name: "AliasExport", to: externalRoot.appendingPathComponent("Alias.wamp"))) { error in
            XCTAssertEqual(error as? SkinLibraryError, .unsafePath("AliasExport"))
        }
    }

    // MARK: - Import test fixtures

    private func writeFreeformChromeSkinDirectory(
        at dir: URL,
        manifestName: String?,
        channelsWidth: Int = 230
    ) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let nameLine = manifestName.map { "\"name\": \"\($0)\"," } ?? ""
        let json = """
        {
          "version": "4.0",
          \(nameLine)
          "windowShape": {
            "kind": "polygons",
            "polygons": [{ "points": [{"x":0,"y":0},{"x":1000,"y":0},{"x":1000,"y":700},{"x":0,"y":700}] }]
          },
          "chrome": {
            "mode": "baked",
            "image": "chrome.png",
            "width": 1000,
            "height": 700,
            "interiorRect": { "x": 40, "y": 60, "width": 920, "height": 580 }
          },
          "layout": {
            "islands": {
              "channels": { "rect": { "x": 40, "y": 60, "width": \(channelsWidth), "height": 580 } },
              "screen": { "rect": { "x": 290, "y": 60, "width": 520, "height": 580 } }
            }
          }
        }
        """
        try Data(json.utf8).write(to: dir.appendingPathComponent("skin.json"))

        let width = 2000
        let height = 1400
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = 0x20
            pixels[i + 1] = 0x28
            pixels[i + 2] = 0x38
            pixels[i + 3] = 0xFF
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        let image = try XCTUnwrap(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(
            dir.appendingPathComponent("chrome.png") as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func writeZipArchive(at url: URL, entries: [(path: String, data: Data)]) throws {
        let archive = try Archive(url: url, accessMode: .create)
        for entry in entries {
            try archive.addEntry(
                with: entry.path,
                type: .file,
                uncompressedSize: Int64(entry.data.count),
                compressionMethod: .deflate
            ) { position, size in
                let start = Int(position)
                let end = min(start + size, entry.data.count)
                return entry.data.subdata(in: start..<end)
            }
        }
    }
}
