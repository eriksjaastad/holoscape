import XCTest
@testable import Holoscape

/// PR A coverage for `SkinEngine.loadComposite(named:)` — the atomic
/// "load a skin fully" entry point shared by the Appearance Settings
/// picker, the launch-time persistence load, and (Task 11) the
/// FSEventStream hot-reload path.
///
/// Four shapes the method must handle:
///   1. "Default" → sentinel, no disk touch
///   2. Unknown skin name → SkinLoadError.notFound
///   3. Malformed skin.json → SkinLoadError.parseFailure
///   4. Valid v2 manifest → LoadedSkin with resolved surfaces and fonts
///
/// Uses `HOLOSCAPE_CONFIG_DIR` to redirect the engine at a per-test
/// temp directory so disk writes don't collide with each other or with
/// the user's real `~/.holoscape/skins/`.
@MainActor
final class SkinEngineLoadCompositeTests: XCTestCase {

    private var tempDir: URL!
    private var skinsDir: URL!
    private var originalEnv: String?

    override func setUp() async throws {
        try await super.setUp()
        tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("holoscape-loadcomposite-\(UUID().uuidString)")
        skinsDir = tempDir.appendingPathComponent("skins")
        try FileManager.default.createDirectory(at: skinsDir, withIntermediateDirectories: true)
        originalEnv = ProcessInfo.processInfo.environment["HOLOSCAPE_CONFIG_DIR"]
        setenv("HOLOSCAPE_CONFIG_DIR", tempDir.path, 1)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
        if let original = originalEnv {
            setenv("HOLOSCAPE_CONFIG_DIR", original, 1)
        } else {
            unsetenv("HOLOSCAPE_CONFIG_DIR")
        }
        try await super.tearDown()
    }

    // MARK: - "Default" sentinel

    func testDefaultReturnsSentinelWithoutTouchingDisk() throws {
        let engine = SkinEngine()
        let loaded = try engine.loadComposite(named: "Default")

        XCTAssertEqual(loaded.name, "Default")
        XCTAssertNil(loaded.surfaces, "Default resolves to nil surfaces so applySkin resets to built-in defaults")
        XCTAssertTrue(loaded.fonts.registeredURLs.isEmpty, "Default registers no fonts")
        XCTAssertTrue(loaded.images.isEmpty, "Default loads no images")
        XCTAssertNil(loaded.skinDir, "Default has no skin directory")
    }

    // MARK: - Unknown skin name

    func testUnknownSkinThrowsNotFound() {
        let engine = SkinEngine()

        XCTAssertThrowsError(try engine.loadComposite(named: "DoesNotExist")) { error in
            guard case SkinLoadError.notFound(let name) = error else {
                XCTFail("Expected SkinLoadError.notFound, got \(error)")
                return
            }
            XCTAssertEqual(name, "DoesNotExist")
        }
    }

    // MARK: - Malformed JSON

    func testMalformedSkinJsonIsTreatedAsNotFound() throws {
        // SkinEngine.loadSkin returns nil for malformed JSON (it's the same
        // early-return as missing file), so loadComposite surfaces it as
        // `.notFound` rather than `.parseFailure`. Document that behavior
        // here so a future refactor that distinguishes the two still
        // satisfies "loadComposite throws on bad input" — callers can't
        // rely on the specific variant.
        let skinDir = skinsDir.appendingPathComponent("Broken")
        try FileManager.default.createDirectory(at: skinDir, withIntermediateDirectories: true)
        try Data("{ not valid json".utf8)
            .write(to: skinDir.appendingPathComponent("skin.json"))

        let engine = SkinEngine()
        XCTAssertThrowsError(try engine.loadComposite(named: "Broken")) { error in
            guard let skinError = error as? SkinLoadError else {
                XCTFail("Expected SkinLoadError, got \(error)")
                return
            }
            switch skinError {
            case .notFound, .parseFailure:
                break  // either variant is acceptable for malformed JSON
            case .cacheDirectoryUnavailable:
                XCTFail("Directory-layout skins do not require the WAMP cache")
            }
        }
    }

    // MARK: - Valid v2 manifest

    func testValidV2SkinReturnsResolvedSurfaces() throws {
        let skinDir = skinsDir.appendingPathComponent("Garish")
        try FileManager.default.createDirectory(at: skinDir, withIntermediateDirectories: true)
        let json = """
        {
          "version": "2.0",
          "name": "Garish",
          "surfaces": {
            "window.background": { "fill": { "kind": "color", "value": "#ff00ff" } },
            "tabBar.container":  { "fill": { "kind": "color", "value": "#ffff00" } }
          }
        }
        """
        try Data(json.utf8).write(to: skinDir.appendingPathComponent("skin.json"))

        let engine = SkinEngine()
        let loaded = try engine.loadComposite(named: "Garish")

        XCTAssertEqual(loaded.name, "Garish")
        XCTAssertEqual(loaded.skinDir?.lastPathComponent, "Garish")

        guard let surfaces = loaded.surfaces else {
            XCTFail("Expected surfaces dict to be non-nil for a skin with v2 surfaces")
            return
        }
        XCTAssertNotNil(surfaces[.windowBackground],
                        "window.background key resolves from the manifest")
        XCTAssertNotNil(surfaces[.tabBarContainer],
                        "tabBar.container key resolves from the manifest")
        // Keys NOT in the manifest fall back to defaults when
        // MainWindowController builds its SkinContext from these surfaces.
        XCTAssertNil(surfaces[.sidebarContainer],
                     "Unmapped keys are absent from the result — defaults fill in at SkinContext build time")
    }

    // MARK: - Unknown surface keys (forward compat)

    func testUnknownSurfaceKeysAreSkippedNotFatal() throws {
        let skinDir = skinsDir.appendingPathComponent("ForwardCompat")
        try FileManager.default.createDirectory(at: skinDir, withIntermediateDirectories: true)
        let json = """
        {
          "version": "99.0",
          "name": "ForwardCompat",
          "surfaces": {
            "window.background":        { "fill": { "kind": "color", "value": "#123456" } },
            "future.surface.from.v99":  {
              "fill": { "kind": "color", "value": "#abcdef" },
              "states": [
                {
                  "name": "future-state",
                  "match": { "futureReactiveUniform": 42 },
                  "marker": { "symbol": "?" }
                }
              ]
            }
          }
        }
        """
        try Data(json.utf8).write(to: skinDir.appendingPathComponent("skin.json"))

        let engine = SkinEngine()
        let loaded = try engine.loadComposite(named: "ForwardCompat")

        guard let surfaces = loaded.surfaces else {
            XCTFail("Known-key surface should still resolve even when siblings are unknown")
            return
        }
        XCTAssertNotNil(surfaces[.windowBackground])
        XCTAssertEqual(surfaces.count, 1,
                       "Unknown surface keys are logged and skipped; only the known key resolves")
    }

    func testUnknownStateMatchKeyFailsClosedBeforeAnySurfaceIsReturned() throws {
        let skinDir = skinsDir.appendingPathComponent("InvalidStateMatch")
        try FileManager.default.createDirectory(at: skinDir, withIntermediateDirectories: true)
        let json = """
        {
          "version": "4.0",
          "name": "InvalidStateMatch",
          "surfaces": {
            "window.background": { "fill": { "kind": "color", "value": "#123456" } },
            "tabBar.tab.active": {
              "states": [
                {
                  "name": "running",
                  "match": { "notAReactiveState": 1 },
                  "marker": { "symbol": "?" }
                }
              ]
            }
          }
        }
        """
        try Data(json.utf8).write(to: skinDir.appendingPathComponent("skin.json"))

        XCTAssertThrowsError(try SkinEngine().loadComposite(named: "InvalidStateMatch")) { error in
            guard case SkinLoadError.parseFailure(let reason) = error else {
                return XCTFail("Expected fail-closed parseFailure, got \(error)")
            }
            XCTAssertTrue(reason.contains("state"), reason)
        }
    }

    func testOverlengthStateMarkerFailsClosedIndependentlyOfMatchValidation() throws {
        let skinDir = skinsDir.appendingPathComponent("InvalidStateMarker")
        try FileManager.default.createDirectory(at: skinDir, withIntermediateDirectories: true)
        let json = """
        {
          "version": "4.0",
          "name": "InvalidStateMarker",
          "surfaces": {
            "window.background": { "fill": { "kind": "color", "value": "#123456" } },
            "tabBar.tab.active": {
              "states": [
                {
                  "name": "running",
                  "match": { "channelConnectionState": 0 },
                  "marker": { "symbol": "TOO-LONG" }
                }
              ]
            }
          }
        }
        """
        try Data(json.utf8).write(to: skinDir.appendingPathComponent("skin.json"))

        XCTAssertThrowsError(try SkinEngine().loadComposite(named: "InvalidStateMarker")) { error in
            guard case SkinLoadError.parseFailure(let reason) = error else {
                return XCTFail("Expected fail-closed parseFailure, got \(error)")
            }
            XCTAssertTrue(reason.contains("marker"), reason)
        }
    }

    func testAllReactiveSnapshotMatchKeysAndTimestampsAreAccepted() throws {
        let skinDir = skinsDir.appendingPathComponent("CompleteMatchContract")
        try FileManager.default.createDirectory(at: skinDir, withIntermediateDirectories: true)
        let json = """
        {
          "version": "4.0",
          "name": "CompleteMatchContract",
          "surfaces": {
            "tabBar.tab.normal": {
              "states": [
                {
                  "name": "all-supported-fields",
                  "match": {
                    "agentState": 0,
                    "previousAgentState": 0,
                    "commandState": 0,
                    "previousCommandState": 0,
                    "lastCommandExitCode": 0,
                    "channelId": 0,
                    "channelIsActive": 0,
                    "channelUnread": 0,
                    "channelConnectionState": 0,
                    "notificationKind": 0,
                    "outputEventCount": 0,
                    "spriteState": 0,
                    "timeSince": {
                      "iTimeAgentStateChange": { "$gte": 0 },
                      "iTimeLastOutput": { "$gte": 0 },
                      "iTimeLastNotification": { "$gte": 0 },
                      "iTimeCommandStart": { "$gte": 0 },
                      "iTimeCommandEnd": { "$gte": 0 }
                    }
                  },
                  "marker": { "symbol": "A" }
                }
              ]
            }
          }
        }
        """
        try Data(json.utf8).write(to: skinDir.appendingPathComponent("skin.json"))

        XCTAssertNoThrow(try SkinEngine().loadComposite(named: "CompleteMatchContract"))
    }

    func testMissingOrCorruptStateImageFailsClosed() throws {
        for (skinName, assetData) in [
            ("MissingStateImage", nil),
            ("CorruptStateImage", Data("not a png".utf8)),
        ] {
            let skinDir = skinsDir.appendingPathComponent(skinName)
            try FileManager.default.createDirectory(at: skinDir, withIntermediateDirectories: true)
            let json = """
            {
              "version": "4.0",
              "name": "\(skinName)",
              "surfaces": {
                "tabBar.tab.normal": {
                  "states": [
                    {
                      "name": "running",
                      "match": { "channelConnectionState": 1 },
                      "fill": { "kind": "image", "path": "state.png", "tile": "stretch" }
                    }
                  ]
                }
              }
            }
            """
            try Data(json.utf8).write(to: skinDir.appendingPathComponent("skin.json"))
            if let assetData {
                try assetData.write(to: skinDir.appendingPathComponent("state.png"))
            }

            XCTAssertThrowsError(try SkinEngine().loadComposite(named: skinName), skinName) { error in
                guard case SkinLoadError.parseFailure(let reason) = error else {
                    return XCTFail("Expected fail-closed parseFailure, got \(error)")
                }
                XCTAssertTrue(reason.contains("state fill"), reason)
            }
        }
    }

    func testValidStateImageIsAvailableToLiveSkinContext() throws {
        let skinDir = skinsDir.appendingPathComponent("StateImage")
        try FileManager.default.createDirectory(at: skinDir, withIntermediateDirectories: true)
        let json = """
        {
          "version": "4.0",
          "name": "StateImage",
          "surfaces": {
            "tabBar.tab.active": {
              "states": [
                {
                  "name": "running",
                  "match": { "channelConnectionState": 0 },
                  "fill": { "kind": "image", "path": "state.png", "tile": "ninepatch" }
                }
              ]
            }
          }
        }
        """
        try Data(json.utf8).write(to: skinDir.appendingPathComponent("skin.json"))
        try writePNG(to: skinDir.appendingPathComponent("state.png"))
        try Data(#"{"stretchX":[0,1],"stretchY":[0,1]}"#.utf8)
            .write(to: skinDir.appendingPathComponent("state.ninepatch.json"))

        let loaded = try SkinEngine().loadComposite(named: "StateImage")
        let snapshot = ReactiveUniformSnapshot()
        snapshot.setChannelConnectionState(0)
        let context = MainWindowController.buildSkinContext(
            overriding: loaded.surfaces,
            reactive: snapshot,
            images: loaded.images,
            ninepatches: loaded.ninepatches
        )

        guard case .image(_, let tile, let ninepatch, _) = context.currentState(for: .tabBarTabActive).fill else {
            return XCTFail("A validated state image must remain available after the live context is built")
        }
        XCTAssertEqual(tile, .ninepatch)
        XCTAssertEqual(ninepatch, NinepatchSidecar(stretchX: [0, 1], stretchY: [0, 1]))
    }

    func testMalformedNestedStatePresentationFailsClosed() throws {
        let invalidStates = [
            "\"text\": { \"color\": \"#ffffff\", \"shadow\": { \"color\": \"not-a-color\", \"opacity\": 1, \"blur\": 2, \"offsetX\": 0, \"offsetY\": 0 } }",
            "\"animation\": { \"fill\": { \"duration\": 0.2, \"curve\": \"futureCurve\" } }",
        ]

        for (index, invalidState) in invalidStates.enumerated() {
            let skinName = "InvalidNestedState\(index)"
            let skinDir = skinsDir.appendingPathComponent(skinName)
            try FileManager.default.createDirectory(at: skinDir, withIntermediateDirectories: true)
            let json = """
            {
              "version": "4.0",
              "name": "\(skinName)",
              "surfaces": {
                "tabBar.tab.active": {
                  "states": [
                    {
                      "name": "running",
                      "match": { "channelConnectionState": 0 },
                      \(invalidState)
                    }
                  ]
                }
              }
            }
            """
            try Data(json.utf8).write(to: skinDir.appendingPathComponent("skin.json"))

            XCTAssertThrowsError(try SkinEngine().loadComposite(named: skinName), skinName) { error in
                guard case SkinLoadError.parseFailure(let reason) = error else {
                    return XCTFail("Expected fail-closed parseFailure, got \(error)")
                }
                XCTAssertTrue(reason.contains("state presentation"), reason)
            }
        }
    }

    // MARK: - v1-only manifest (no surfaces block)

    func testV1OnlyManifestReturnsNilSurfaces() throws {
        // v1 manifests carry no `surfaces` dict. loadComposite returns
        // nil surfaces so the caller falls back to built-in defaults
        // for the chrome while the v1 apply path still runs separately.
        let skinDir = skinsDir.appendingPathComponent("V1Only")
        try FileManager.default.createDirectory(at: skinDir, withIntermediateDirectories: true)
        let json = """
        {
          "windowBackground": "#1a1a2e",
          "ansiColors": ["#000","#800","#080","#880","#008","#808","#088","#888",
                         "#444","#f00","#0f0","#ff0","#00f","#f0f","#0ff","#fff"]
        }
        """
        try Data(json.utf8).write(to: skinDir.appendingPathComponent("skin.json"))

        let engine = SkinEngine()
        let loaded = try engine.loadComposite(named: "V1Only")

        XCTAssertNil(loaded.surfaces,
                     "v1-only manifest (no surfaces dict) resolves to nil so chrome uses defaults")
        XCTAssertTrue(loaded.images.isEmpty)
    }

    func testManifestLayoutIsCarriedThroughLoadedSkin() throws {
        let skinDir = skinsDir.appendingPathComponent("Vesselized")
        try FileManager.default.createDirectory(at: skinDir, withIntermediateDirectories: true)
        let json = """
        {
          "version": "4.0",
          "name": "Vesselized",
          "layout": {
            "vesselGap": 24,
            "channelVessel": {
              "dock": "left",
              "size": 248,
              "capStart": 96,
              "capEnd": 56,
              "height": 618,
              "verticalAlign": "top",
              "verticalOffset": 18,
              "variant": "mercuryControlSpine"
            },
            "screenVessel": {
              "viewportInsets": { "top": 12, "right": 14, "bottom": 14, "left": 12 },
              "variant": "mercuryScreenBody"
            },
            "seam": { "thickness": 20, "style": "mechanical" }
          }
        }
        """
        try Data(json.utf8).write(to: skinDir.appendingPathComponent("skin.json"))

        let engine = SkinEngine()
        let loaded = try engine.loadComposite(named: "Vesselized")

        XCTAssertEqual(loaded.layout?.channelVessel?.dock, .left)
        XCTAssertEqual(loaded.layout?.channelVessel?.size, 248)
        XCTAssertEqual(loaded.layout?.channelVessel?.height, 618)
        XCTAssertEqual(loaded.layout?.channelVessel?.verticalAlign, .top)
        XCTAssertEqual(loaded.layout?.channelVessel?.verticalOffset, 18)
        XCTAssertEqual(loaded.layout?.channelVessel?.variant, .mercuryControlSpine)
        XCTAssertEqual(loaded.layout?.vesselGap, 24)
        XCTAssertEqual(loaded.layout?.screenVessel?.viewportInsets.top, 12)
        XCTAssertEqual(loaded.layout?.screenVessel?.variant, .mercuryScreenBody)
        XCTAssertEqual(loaded.layout?.seam?.thickness, 20)
        XCTAssertEqual(loaded.layout?.seam?.style, .mechanical)
    }

    func testIslandsStrippedWhenChromeDescriptorMissing() throws {
        let skinDir = skinsDir.appendingPathComponent("IslandsWithoutChrome")
        try FileManager.default.createDirectory(at: skinDir, withIntermediateDirectories: true)
        let json = """
        {
          "version": "4.0",
          "name": "IslandsWithoutChrome",
          "layout": {
            "islands": {
              "channels": { "rect": { "x": 20, "y": 40, "width": 230, "height": 500 } },
              "screen": { "rect": { "x": 270, "y": 40, "width": 600, "height": 500 } }
            }
          }
        }
        """
        try Data(json.utf8).write(to: skinDir.appendingPathComponent("skin.json"))

        let loaded = try SkinEngine().loadComposite(named: "IslandsWithoutChrome")
        XCTAssertNil(loaded.chrome)
        XCTAssertNil(loaded.layout?.islands, "Islands must be cleared when chrome mode is inactive")
        XCTAssertNotNil(loaded.validationBannerReason)
    }

    private func writePNG(to url: URL) throws {
        let image = NSImage(size: NSSize(width: 1, height: 1))
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 1, height: 1).fill()
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "SkinEngineLoadCompositeTests", code: 1)
        }
        try png.write(to: url)
    }
}
