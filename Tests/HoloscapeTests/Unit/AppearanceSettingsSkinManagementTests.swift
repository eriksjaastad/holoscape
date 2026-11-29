import AppKit
import XCTest
import ZIPFoundation
@testable import Holoscape

@MainActor
final class AppearanceSettingsSkinManagementTests: XCTestCase {
    private var root: URL!
    private var configService: ConfigService!
    private var engine: SkinEngine!
    private var library: SkinLibraryService!

    override func setUp() async throws {
        try await super.setUp()
        root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("appearance-skins-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        configService = ConfigService(configDir: root.appendingPathComponent("config"))
        engine = SkinEngine(skinsDirectoryOverride: root.appendingPathComponent("skins"), bundledSkinsDirectoryOverride: root.appendingPathComponent("bundle"))
        library = SkinLibraryService(engine: engine)
    }

    override func tearDown() async throws {
        if let root, FileManager.default.fileExists(atPath: root.path) {
            try FileManager.default.removeItem(at: root)
        }
        try await super.tearDown()
    }

    func testButtonsAreAccessibleAndSafeByDefault() throws {
        let controller = TestAppearanceController(config: configService.load().appearance, configService: configService, skinEngine: engine, skinLibraryService: library)
        XCTAssertTrue(controller._importSkinButtonForTesting.accessibilityIdentifier() == "skin-import-button")
        XCTAssertTrue(controller._importSkinButtonForTesting.isEnabled)
        XCTAssertTrue(controller._createSkinButtonForTesting.accessibilityIdentifier() == "skin-create-button")
        XCTAssertFalse(controller._duplicateSkinButtonForTesting.isEnabled)
        XCTAssertEqual(controller._exportSkinButtonForTesting.accessibilityIdentifier(), "skin-export-button")
        XCTAssertFalse(controller._exportSkinButtonForTesting.isEnabled)
        XCTAssertFalse(controller._revealSkinButtonForTesting.isEnabled)
        XCTAssertEqual(controller._reloadSkinButtonForTesting.accessibilityIdentifier(), "skin-reload-button")
        XCTAssertFalse(controller._reloadSkinButtonForTesting.isEnabled)
        XCTAssertFalse(controller._deleteSkinButtonForTesting.isEnabled)
        XCTAssertEqual(controller._skinLibraryForTesting.accessibilityIdentifier(), "skin-library")
        XCTAssertEqual(controller._skinCatalogForTesting, [.default])

        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 520, height: 520))
        let contentView = try XCTUnwrap(window.contentView)
        contentView.layoutSubtreeIfNeeded()
        for button in [
            controller._importSkinButtonForTesting,
            controller._createSkinButtonForTesting,
            controller._duplicateSkinButtonForTesting,
            controller._exportSkinButtonForTesting,
            controller._revealSkinButtonForTesting,
            controller._reloadSkinButtonForTesting,
            controller._deleteSkinButtonForTesting,
        ] {
            let frame = button.convert(button.bounds, to: contentView)
            XCTAssertGreaterThanOrEqual(frame.minX, contentView.bounds.minX)
            XCTAssertLessThanOrEqual(frame.maxX, contentView.bounds.maxX)
            XCTAssertGreaterThanOrEqual(frame.width, button.intrinsicContentSize.width)
        }
    }

    func testLibraryShowsManifestMetadataAndSelectionUsesStableIdentifier() throws {
        let bundled = root.appendingPathComponent("bundle/MercuryDeck")
        try FileManager.default.createDirectory(at: bundled, withIntermediateDirectories: true)
        try Data(#"{"version":"2.0","name":"Mercury Deck","author":"Holoscape","description":"A tactile control deck."}"#.utf8)
            .write(to: bundled.appendingPathComponent("skin.json"))
        let controller = TestAppearanceController(config: configService.load().appearance, configService: configService, skinEngine: engine, skinLibraryService: library)
        let delegate = AppearanceDelegateSpy()
        controller.settingsDelegate = delegate

        let mercury = try XCTUnwrap(controller._skinCatalogForTesting.first(where: { $0.identifier == "MercuryDeck" }))
        XCTAssertEqual(mercury.displayName, "Mercury Deck")
        XCTAssertEqual(mercury.detailText, "Holoscape · A tactile control deck.")

        controller._selectSkinLibraryItemForTesting(identifier: "MercuryDeck")

        XCTAssertEqual(delegate.selectedNames, ["MercuryDeck"])
        XCTAssertEqual(delegate.changedConfigs.last?.skinName, "MercuryDeck")
        XCTAssertEqual(controller._skinPopupForTesting.titleOfSelectedItem, "Mercury Deck")
    }

    func testRefreshingPopupPreservesIdentifierWhenDisplayNamesCollide() throws {
        for identifier in ["First", "Second"] {
            let skin = root.appendingPathComponent("bundle/\(identifier)")
            try FileManager.default.createDirectory(at: skin, withIntermediateDirectories: true)
            try Data(#"{"version":"2.0","name":"Shared Display Name"}"#.utf8)
                .write(to: skin.appendingPathComponent("skin.json"))
        }
        var config = configService.load().appearance
        config.skinName = "First"
        let controller = TestAppearanceController(
            config: config,
            configService: configService,
            skinEngine: engine,
            skinLibraryService: library
        )
        let popup = controller._skinPopupForTesting

        controller.menuNeedsUpdate(try XCTUnwrap(popup.menu))

        let representedIdentifiers = popup.itemArray.compactMap { $0.representedObject as? String }
        XCTAssertTrue(representedIdentifiers.contains("First"))
        XCTAssertTrue(representedIdentifiers.contains("Second"))
        XCTAssertEqual(popup.selectedItem?.representedObject as? String, "First")
    }

    func testCreateRefreshesSelectsAndUsesDelegateApplyPath() throws {
        let controller = TestAppearanceController(config: configService.load().appearance, configService: configService, skinEngine: engine, skinLibraryService: library)
        controller.promptedNames = ["Aurora"]
        let delegate = AppearanceDelegateSpy()
        controller.settingsDelegate = delegate

        controller._performCreateForTesting()

        XCTAssertTrue(engine.availableSkins().contains("Aurora"))
        XCTAssertEqual(controller._skinPopupForTesting.titleOfSelectedItem, "Aurora")
        XCTAssertEqual(delegate.selectedNames, ["Aurora"])
        XCTAssertEqual(delegate.changedConfigs.last?.skinName, "Aurora")
    }

    func testCreatePersistsStableIdentifierAndFreshControllerRestoresSelection() throws {
        let controller = TestAppearanceController(config: configService.load().appearance, configService: configService, skinEngine: engine, skinLibraryService: library)
        controller.promptedNames = ["Aurora"]

        controller._performCreateForTesting()

        XCTAssertEqual(configService.load().appearance.skinName, "Aurora")
        let freshEngine = SkinEngine(
            skinsDirectoryOverride: root.appendingPathComponent("skins"),
            bundledSkinsDirectoryOverride: root.appendingPathComponent("bundle")
        )
        let freshController = TestAppearanceController(
            config: configService.load().appearance,
            configService: configService,
            skinEngine: freshEngine,
            skinLibraryService: SkinLibraryService(engine: freshEngine)
        )
        XCTAssertEqual(freshController._skinPopupForTesting.selectedItem?.representedObject as? String, "Aurora")
        XCTAssertTrue(freshController._skinCatalogForTesting.contains { $0.identifier == "Aurora" && $0.source == .user })
    }

    func testDuplicateRefreshesSelectsAndUsesDelegateApplyPath() throws {
        _ = try library.create(name: "Source")
        let controller = TestAppearanceController(config: configService.load().appearance, configService: configService, skinEngine: engine, skinLibraryService: library)
        controller._skinPopupForTesting.selectItem(withTitle: "Source")
        controller.promptedNames = ["Copy"]
        let delegate = AppearanceDelegateSpy()
        controller.settingsDelegate = delegate

        controller._performDuplicateForTesting()

        XCTAssertEqual(engine.loadSkin(named: "Copy")?.name, "Copy")
        XCTAssertEqual(controller._skinPopupForTesting.titleOfSelectedItem, "Copy")
        XCTAssertEqual(delegate.selectedNames, ["Copy"])
    }

    func testDuplicateFailureIsVisibleWithoutPartialLibraryOrConfigState() throws {
        let source = try library.create(name: "Source")
        let controller = TestAppearanceController(config: configService.load().appearance, configService: configService, skinEngine: engine, skinLibraryService: library)
        controller._skinPopupForTesting.selectItem(withTitle: "Source")
        try Data("{ invalid".utf8).write(to: source.appendingPathComponent("skin.json"), options: .atomic)
        controller.promptedNames = ["Copy"]
        let delegate = AppearanceDelegateSpy()
        controller.settingsDelegate = delegate

        controller._performDuplicateForTesting()

        XCTAssertEqual(controller.presentedError as? SkinLibraryError, .invalidSource("Source"))
        XCTAssertEqual(controller._skinPopupForTesting.selectedItem?.representedObject as? String, "Source")
        XCTAssertNil(configService.load().appearance.skinName)
        XCTAssertTrue(delegate.selectedNames.isEmpty)
        XCTAssertTrue(delegate.changedConfigs.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("skins/Copy").path))
        let entries = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("skins"), includingPropertiesForKeys: nil)
        XCTAssertFalse(entries.contains { $0.lastPathComponent.hasPrefix(".Copy.staging-") })
    }

    func testDeleteChooserExcludesActiveSkinAndDeletesConfirmedInactiveSkin() throws {
        _ = try library.create(name: "Active")
        _ = try library.create(name: "Inactive")
        var config = configService.load().appearance
        config.skinName = "Active"
        let controller = TestAppearanceController(config: config, configService: configService, skinEngine: engine, skinLibraryService: library)
        controller.skinChosenForDeletion = "Inactive"
        let delegate = AppearanceDelegateSpy()
        controller.settingsDelegate = delegate

        controller._performDeleteForTesting()

        XCTAssertEqual(controller.deletionChoices, ["Inactive"])
        XCTAssertTrue(controller.confirmationRequested)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("skins/Active").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("skins/Inactive").path))
        XCTAssertFalse(controller._skinCatalogForTesting.contains { $0.identifier == "Inactive" })
        XCTAssertEqual(controller._skinPopupForTesting.selectedItem?.representedObject as? String, "Active")
        XCTAssertTrue(delegate.selectedNames.isEmpty)
        XCTAssertTrue(delegate.changedConfigs.isEmpty)
    }

    func testDeleteIsDisabledWhenNoInactiveUserSkinExists() throws {
        _ = try library.create(name: "Active")
        var config = configService.load().appearance
        config.skinName = "Active"
        let controller = TestAppearanceController(config: config, configService: configService, skinEngine: engine, skinLibraryService: library)
        XCTAssertFalse(controller._deleteSkinButtonForTesting.isEnabled)
        controller._performDeleteForTesting()
        XCTAssertFalse(controller.confirmationRequested)
    }

    func testRevealUsesSelectedResolvedURLWithoutOpeningFinderInTest() throws {
        let created = try library.create(name: "Revealable")
        let controller = TestAppearanceController(config: configService.load().appearance, configService: configService, skinEngine: engine, skinLibraryService: library)
        controller._skinPopupForTesting.selectItem(withTitle: "Revealable")

        controller._performRevealForTesting()

        XCTAssertEqual(controller.revealedURL, created)
    }

    func testTypedServiceErrorIsPresented() {
        let controller = TestAppearanceController(config: configService.load().appearance, configService: configService, skinEngine: engine, skinLibraryService: library)
        controller.promptedNames = ["Default"]
        controller._performCreateForTesting()
        XCTAssertEqual(controller.presentedError as? SkinLibraryError, .invalidName("Default"))
    }

    func testDefaultSelectionRestoresModernDarkPaletteWithoutOverrides() throws {
        _ = try library.create(name: "Custom")
        var config = configService.load().appearance
        config.themeName = "Dark"
        config.themeOverrides = nil
        let controller = TestAppearanceController(config: config, configService: configService, skinEngine: engine, skinLibraryService: library)
        let delegate = AppearanceDelegateSpy()
        controller.settingsDelegate = delegate

        controller._applySelectedSkinForTesting(named: "Custom")
        controller._applySelectedSkinForTesting(named: "Default")

        let restored = try XCTUnwrap(delegate.changedConfigs.last)
        XCTAssertEqual(restored.backgroundColor, "#10151d")
        XCTAssertEqual(restored.ansiColors?["black"], "#10151d")
        XCTAssertEqual(restored.ansiColors?["red"], "#ff6b7a")
        XCTAssertEqual(restored.ansiColors?["foreground"], "#e7f2f8")
    }

    func testCustomSkinToDefaultRestoresThemePaletteButKeepsOverridesAndUserAppearance() throws {
        _ = try library.create(name: "Custom")
        let paletteSkinDir = root.appendingPathComponent("skins/PaletteSkin", isDirectory: true)
        try FileManager.default.createDirectory(at: paletteSkinDir, withIntermediateDirectories: true)
        let paletteManifest = SkinDefinition(
            windowBackground: "#220022",
            textForeground: "#fedcba",
            ansiColors: Array(repeating: "#112233", count: 16),
            version: "1.0",
            name: "Palette Skin"
        )
        try JSONEncoder().encode(paletteManifest).write(to: paletteSkinDir.appendingPathComponent("skin.json"))
        let plainSkinDir = root.appendingPathComponent("skins/PlainSkin", isDirectory: true)
        try FileManager.default.createDirectory(at: plainSkinDir, withIntermediateDirectories: true)
        let plainManifest = SkinDefinition(
            windowBackground: "#121619",
            version: "1.0",
            name: "Plain Skin"
        )
        try JSONEncoder().encode(plainManifest).write(to: plainSkinDir.appendingPathComponent("skin.json"))

        var config = configService.load().appearance
        config.themeName = "Dark"
        config.themeOverrides = ["backgroundColor": "#abcdef", "red": "#123456", "foreground": "#fedcba"]
        config.transparency = 0.62
        config.fontFamily = "Menlo"
        config.fontSize = 15
        config.customShaderPath = "demos/scanlines.glsl"
        let controller = TestAppearanceController(config: config, configService: configService, skinEngine: engine, skinLibraryService: library)
        let delegate = AppearanceDelegateSpy()
        controller.settingsDelegate = delegate

        controller._applySelectedSkinForTesting(named: "PaletteSkin")
        XCTAssertEqual(delegate.changedConfigs.last?.backgroundColor, "#220022")
        XCTAssertEqual(delegate.changedConfigs.last?.ansiColors?["red"], "#112233")

        controller._applySelectedSkinForTesting(named: "PlainSkin")
        XCTAssertEqual(delegate.changedConfigs.last?.backgroundColor, "#121619")
        XCTAssertEqual(delegate.changedConfigs.last?.ansiColors?["red"], "#123456")

        controller._applySelectedSkinForTesting(named: "Custom")
        controller._applySelectedSkinForTesting(named: "Default")

        let restored = try XCTUnwrap(delegate.changedConfigs.last)
        XCTAssertEqual(restored.skinName, "Default")
        XCTAssertEqual(restored.backgroundColor, "#abcdef")
        XCTAssertEqual(restored.ansiColors?["red"], "#123456")
        XCTAssertEqual(restored.ansiColors?["foreground"], "#fedcba")
        XCTAssertEqual(restored.transparency, 0.62)
        XCTAssertEqual(restored.fontFamily, "Menlo")
        XCTAssertEqual(restored.fontSize, 15)
        XCTAssertEqual(restored.customShaderPath, "demos/scanlines.glsl")
    }

    func testImportRefreshesAppliesAndHandlesDuplicateNameViaImportPrompt() throws {
        let wampURL = root.appendingPathComponent("BundleSkin.wamp")
        let manifest = Data(#"{"version":"2.0","name":"BundleSkin","author":"Artist"}"#.utf8)
        let archive = try Archive(url: wampURL, accessMode: .create)
        try archive.addEntry(
            with: "skin.json",
            type: .file,
            uncompressedSize: Int64(manifest.count),
            compressionMethod: .deflate
        ) { position, size in
            let start = Int(position)
            return manifest.subdata(in: start..<min(start + size, manifest.count))
        }

        let controller = TestAppearanceController(config: configService.load().appearance, configService: configService, skinEngine: engine, skinLibraryService: library)
        let delegate = AppearanceDelegateSpy()
        controller.settingsDelegate = delegate
        controller.importURL = wampURL

        controller._performImportForTesting()

        XCTAssertTrue(engine.availableSkins().contains("BundleSkin"))
        XCTAssertEqual(controller._skinPopupForTesting.selectedItem?.representedObject as? String, "BundleSkin")
        XCTAssertEqual(delegate.selectedNames, ["BundleSkin"])
        XCTAssertEqual(configService.load().appearance.skinName, "BundleSkin")

        controller.promptedNames = ["BundleSkin Copy"]
        controller._performImportForTesting()

        XCTAssertEqual(controller.lastPromptConfirmTitle, "Import")
        XCTAssertTrue(engine.availableSkins().contains("BundleSkin Copy"))
        XCTAssertEqual(controller._skinPopupForTesting.selectedItem?.representedObject as? String, "BundleSkin Copy")
        XCTAssertEqual(delegate.selectedNames, ["BundleSkin", "BundleSkin Copy"])
    }

    func testExportAndReloadActionsPackageWampAndReapplyEditedManifest() throws {
        let skinDir = try library.create(name: "EditableSkin")
        let controller = TestAppearanceController(config: configService.load().appearance, configService: configService, skinEngine: engine, skinLibraryService: library)
        let delegate = AppearanceDelegateSpy()
        controller.settingsDelegate = delegate

        controller._selectSkinLibraryItemForTesting(identifier: "EditableSkin")
        XCTAssertTrue(controller._exportSkinButtonForTesting.isEnabled)
        XCTAssertTrue(controller._reloadSkinButtonForTesting.isEnabled)

        let exportURL = root.appendingPathComponent("EditableSkin.wamp")
        controller.exportURL = exportURL
        controller._performExportForTesting()
        XCTAssertNil(controller.presentedError)
        XCTAssertTrue(FileManager.default.fileExists(atPath: exportURL.path))
        let extracted = try engine.wampLoader.unzipIfNeeded(bundleURL: exportURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: extracted.appendingPathComponent("skin.json").path))

        let editedManifest = ##"{"version":"2.0","name":"Editable Skin Updated","windowBackground":"#224466"}"##
        try Data(editedManifest.utf8).write(to: skinDir.appendingPathComponent("skin.json"))

        controller._performReloadForTesting()

        XCTAssertEqual(controller._skinPopupForTesting.selectedItem?.representedObject as? String, "EditableSkin")
        XCTAssertEqual(controller._skinPopupForTesting.titleOfSelectedItem, "Editable Skin Updated")
        XCTAssertEqual(delegate.selectedNames.last, "EditableSkin")
        XCTAssertEqual(delegate.changedConfigs.last?.backgroundColor, "#224466")
    }
}

@MainActor
private final class AppearanceDelegateSpy: AppearanceSettingsDelegate {
    var selectedNames: [String] = []
    var changedConfigs: [AppearanceConfig] = []
    func appearanceSettingsDidChange(_ settings: AppearanceConfig) { changedConfigs.append(settings) }
    func appearanceSettingsDidSelectSkin(_ name: String) { selectedNames.append(name) }
    func appearanceSettingsDidRequestScrollbackStorage() {}
}

@MainActor
private final class TestAppearanceController: AppearanceSettingsWindowController {
    var promptedNames: [String] = []
    var presentedError: Error?
    var confirmationRequested = false
    var deletionChoices: [String] = []
    var skinChosenForDeletion: String?
    var revealedURL: URL?

    var importURL: URL?
    var exportURL: URL?
    var lastPromptConfirmTitle: String?

    override func chooseSkinImportURL() -> URL? { importURL }
    override func chooseSkinExportURL(suggestedName: String) -> URL? { exportURL }
    override func promptForSkinName(title: String, message: String, confirmTitle: String = "Create") -> String? {
        lastPromptConfirmTitle = confirmTitle
        return promptedNames.isEmpty ? nil : promptedNames.removeFirst()
    }
    override func confirmSkinDeletion(name: String) -> Bool { confirmationRequested = true; return true }
    override func chooseSkinForDeletion(from names: [String]) -> String? {
        deletionChoices = names
        return skinChosenForDeletion
    }
    override func revealSkinURL(_ url: URL) { revealedURL = url }
    override func showSkinError(_ error: Error) { presentedError = error }
}
