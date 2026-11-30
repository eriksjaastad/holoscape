import AppKit
import XCTest
@testable import Holoscape

@MainActor
final class SurfaceTranslucencyTests: XCTestCase {
    private let translucentBg = NSColor(hex: "#080d1880")!

    private func makeSkinContext(
        overrides: [SurfaceKey: NSColor]
    ) -> SkinContext {
        let snap = ReactiveUniformSnapshot()
        var surfaces = SkinContext.builtInDefaults(reactive: snap).allResolvedSurfacesForTesting
        for (key, color) in overrides {
            var resolved = surfaces[key] ?? SkinContext.defaultSurface(for: key)
            resolved.fill = .color(color)
            surfaces[key] = resolved
        }
        return SkinContext(surfaces: surfaces, reactive: snap)
    }

    private func renderLayerAlphaGrid(_ view: NSView, size: NSSize) -> (data: [UInt8], width: Int, height: Int) {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear

        let host = NSView(frame: NSRect(origin: .zero, size: size))
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        host.layer?.isOpaque = false
        window.contentView = host

        view.frame = NSRect(origin: .zero, size: size)
        host.addSubview(view)
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()

        let w = Int(size.width)
        let h = Int(size.height)
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        bytes.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                XCTFail("Failed to build RGBA context")
                return
            }
            ctx.clear(CGRect(origin: .zero, size: size))
            view.layer?.render(in: ctx)
        }
        window.orderOut(nil)
        window.close()
        return (bytes, w, h)
    }

    private func alphaAt(x: Int, y: Int, grid: (data: [UInt8], width: Int, height: Int)) -> UInt8 {
        grid.data[(y * grid.width + x) * 4 + 3]
    }

    func testHoloscapeTerminalViewRendersTranslucentBackgroundWithOpaqueGlyphs() throws {
        let term = HoloscapeTerminalView(frame: NSRect(x: 0, y: 0, width: 220, height: 96))
        var appearance = AppearanceConfig.default
        appearance.backgroundColor = "#080d18"
        appearance.ansiColors = ["foreground": "#ffffff"]
        term.applyAppearance(appearance)

        // Skin window.background 8-digit hex must override opaque legacy AppearanceConfig.backgroundColor.
        term.skinContext = makeSkinContext(overrides: [.windowBackground: translucentBg])
        term.feed(text: "██████████\r\n")

        XCTAssertEqual(term.nativeBackgroundColor, translucentBg)
        XCTAssertFalse(term.isOpaque)
        XCTAssertEqual(term.layer?.isOpaque, false)

        let grid = renderLayerAlphaGrid(term, size: NSSize(width: 220, height: 96))
        let layerBg = try XCTUnwrap(term.layer?.backgroundColor)
        XCTAssertEqual(layerBg.alpha, translucentBg.alphaComponent, accuracy: 0.02, "Terminal layer.backgroundColor lost alpha")

        // SwiftTerm paints glyphs in draw(_:) after clearing default-bg pixels (alpha=0),
        // letting layer.backgroundColor composite translucency underneath. Verify both:
        // empty cells stay un-painted (0) in the draw pass while compositing over layerBg
        // yields ~0.50 alpha, and glyph pixels composite to opaque (>= 240).
        let drawEmptyAlpha = alphaAt(x: 180, y: 80, grid: grid)
        XCTAssertEqual(drawEmptyAlpha, 0, "SwiftTerm draw buffer must not paint opaque over empty cells")
        let fgAlpha = Double(drawEmptyAlpha) / 255.0
        let compositeAlpha = fgAlpha + (1.0 - fgAlpha) * Double(layerBg.alpha)
        let compositeEmptyAlpha = UInt8((compositeAlpha * 255.0).rounded())
        XCTAssertGreaterThan(compositeEmptyAlpha, 90)
        XCTAssertLessThan(compositeEmptyAlpha, 170)

        // Top-left cell glyphs remain crisp/opaque over the translucent terminal background.
        let topStripMaxAlpha = (0..<28).flatMap { y in
            (0..<80).map { x in alphaAt(x: x, y: y, grid: grid) }
        }.max() ?? 0
        XCTAssertGreaterThanOrEqual(topStripMaxAlpha, 240, "Terminal foreground glyphs must stay opaque")

        // Opaque skins (Default / MercuryDeck) stay fully opaque.
        var mercuryConfig = AppearanceConfig.default
        mercuryConfig.backgroundColor = "#121619"
        let snap = ReactiveUniformSnapshot()
        var mercurySurfaces = SkinContext.builtInDefaults(reactive: snap).allResolvedSurfacesForTesting
        var grad = SkinContext.defaultSurface(for: .windowBackground)
        grad.fill = .gradient(.vertical, [GradientStop(offset: 0, color: "#121619"), GradientStop(offset: 1, color: "#1e262c")])
        mercurySurfaces[.windowBackground] = grad
        term.skinContext = SkinContext(surfaces: mercurySurfaces, reactive: snap)
        term.applyAppearance(mercuryConfig)
        XCTAssertEqual(term.nativeBackgroundColor.hexString, "#121619")
        XCTAssertTrue(term.isOpaque)
        XCTAssertEqual(term.layer?.isOpaque, true)
        XCTAssertEqual(term.layer?.backgroundColor?.alpha ?? 0, 1.0, accuracy: 0.01)
    }

    func testTextChannelsStayTranslucentAcrossScrollViewAndTurnsWhileTextStaysOpaque() throws {
        let chat = GroupChatChannelController(id: UUID(), apiURL: "https://chat.example.com", apiKey: "key", label: "Chat", instanceNumber: nil)
        let mcp = MCPChannelController(id: UUID(), endpoint: URL(string: "https://mcp.example.com")!, label: "MCP", instanceNumber: nil)
        let bridge = BridgeChannelController(id: UUID(), channelManager: ChannelManager(configService: ConfigService()), instanceNumber: nil)

        let defaultBg = TextChannelSkinApplier.defaultBackgroundColor
        XCTAssertEqual(chat.backgroundColorForTesting, defaultBg)
        XCTAssertEqual(mcp.backgroundColorForTesting, defaultBg)
        XCTAssertEqual(bridge.backgroundColorForTesting, defaultBg)

        let snap = ReactiveUniformSnapshot()
        var surfaces = SkinContext.builtInDefaults(reactive: snap).allResolvedSurfacesForTesting
        let customText = NSColor(red: 0.90, green: 0.95, blue: 1.0, alpha: 1.0)
        surfaces[.windowBackground] = SkinContext.ResolvedSurface(
            fill: .color(translucentBg),
            border: nil,
            corner: .uniform(0),
            padding: .init(),
            shadow: nil,
            font: NSFont.monospacedSystemFont(ofSize: 15, weight: .medium),
            text: .init(color: customText, shadow: nil),
            animation: nil,
            states: []
        )
        let skin = SkinContext(surfaces: surfaces, reactive: snap)
        chat.skinContext = skin
        mcp.skinContext = skin
        bridge.skinContext = skin

        XCTAssertEqual(chat.backgroundColorForTesting, translucentBg)
        XCTAssertEqual(chat.textColorForTesting, customText)
        XCTAssertEqual(chat.fontForTesting?.pointSize, 15)
        XCTAssertEqual(mcp.backgroundColorForTesting, translucentBg)
        XCTAssertEqual(bridge.backgroundColorForTesting, translucentBg)

        for controller in [chat as ChannelController, mcp, bridge] {
            let scroll = try XCTUnwrap(controller.contentView as? NSScrollView)
            XCTAssertFalse(scroll.drawsBackground)
            XCTAssertFalse(scroll.contentView.drawsBackground)
            XCTAssertEqual(scroll.layer?.isOpaque, false)
            let tv = try XCTUnwrap(scroll.documentView as? NSTextView)
            XCTAssertEqual(tv.backgroundColor, translucentBg)
            XCTAssertEqual(tv.layer?.isOpaque, false)
        }

        let scroll = try XCTUnwrap(chat.contentView as? NSScrollView)
        let textView = try XCTUnwrap(scroll.documentView as? NSTextView)
        let sample = GroupChatChannelController.attributedMessage(sender: "claude", body: "Alpha turn", date: Date())
        textView.textStorage?.append(sample)
        // Re-applying skinContext rescales existing turn bands while leaving text foreground opaque.
        chat.skinContext = skin
        let bgAttr = textView.textStorage?.attribute(.backgroundColor, at: 0, effectiveRange: nil) as? NSColor
        let fgAttr = textView.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        XCTAssertEqual(bgAttr?.alphaComponent ?? 1.0, translucentBg.alphaComponent, accuracy: 0.02)
        XCTAssertEqual(fgAttr?.alphaComponent ?? 0.0, 1.0, accuracy: 0.01)

        let grid = renderLayerAlphaGrid(scroll, size: NSSize(width: 240, height: 120))
        let emptyAlpha = alphaAt(x: 200, y: 100, grid: grid)
        XCTAssertGreaterThan(emptyAlpha, 90)
        XCTAssertLessThan(emptyAlpha, 170, "GroupChat NSScrollView/NSTextView leaked opaque backing (\(emptyAlpha))")

        // Reverting to Default restores opaque turn backgrounds and Default hex.
        chat.skinContext = SkinContext.builtInDefaults(reactive: ReactiveUniformSnapshot())
        XCTAssertEqual(chat.backgroundColorForTesting, TextChannelSkinApplier.defaultBackgroundColor)
        let restoredBg = textView.textStorage?.attribute(.backgroundColor, at: 0, effectiveRange: nil) as? NSColor
        XCTAssertEqual(restoredBg?.alphaComponent ?? 0.0, 1.0, accuracy: 0.01)
    }

    func testChromeViewsRenderTranslucentSurfacesAndClearHoverWithoutHiddenBacking() {
        let skin = makeSkinContext(overrides: [
            .sidebarContainer: translucentBg,
            .sidebarRowHover: .clear,
            .sessionLauncherContainer: translucentBg,
            .tabBarContainer: translucentBg,
            .inputBoxField: translucentBg,
            .windowBackground: translucentBg,
        ])

        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: 220, height: 240))
        sidebar.skinContext = skin
        // Explicit transparent sidebarRowHover (#00000000) stays clear instead of falling back to #1a2838.
        let channel = ShellChannelController(id: UUID(), instanceNumber: 1)
        sidebar.updateTabs(channels: [channel], activeId: nil)
        let sidebarGrid = renderLayerAlphaGrid(sidebar, size: NSSize(width: 220, height: 240))
        let sidebarAlpha = alphaAt(x: 110, y: 180, grid: sidebarGrid)
        XCTAssertGreaterThan(sidebarAlpha, 90)
        XCTAssertLessThan(sidebarAlpha, 170, "SidebarView rendered opaque (\(sidebarAlpha))")
        if let doc = sidebar.subviews.compactMap({ $0 as? NSScrollView }).first?.documentView,
           let entry = doc.subviews.compactMap({ $0 as? SidebarTabEntry }).first {
            entry.reconcileHoverState(pointerInside: true, applicationIsActive: true)
            XCTAssertEqual(entry.layer?.backgroundColor?.alpha ?? 1.0, 0.0, accuracy: 0.01)
        }

        let launcher = SessionLauncherView(frame: NSRect(x: 0, y: 0, width: 220, height: 48))
        launcher.skinContext = skin
        let launcherGrid = renderLayerAlphaGrid(launcher, size: NSSize(width: 220, height: 48))
        let launcherAlpha = alphaAt(x: 100, y: 4, grid: launcherGrid)
        XCTAssertGreaterThan(launcherAlpha, 90)
        XCTAssertLessThan(launcherAlpha, 170, "SessionLauncherView rendered opaque (\(launcherAlpha))")

        let tabBar = TabBarView(frame: NSRect(x: 0, y: 0, width: 320, height: 32))
        tabBar.skinContext = skin
        let tabBarGrid = renderLayerAlphaGrid(tabBar, size: NSSize(width: 320, height: 32))
        let tabBarAlpha = alphaAt(x: 300, y: 16, grid: tabBarGrid)
        XCTAssertGreaterThan(tabBarAlpha, 90)
        XCTAssertLessThan(tabBarAlpha, 170, "TabBarView rendered opaque (\(tabBarAlpha))")

        let inputBox = InputBoxView(frame: NSRect(x: 0, y: 0, width: 240, height: 44))
        inputBox.skinContext = skin
        XCTAssertFalse(inputBox.isOpaque, "InputBoxView with translucent fill must report isOpaque == false")
        XCTAssertEqual(inputBox.textColor?.alphaComponent ?? 0.0, 1.0, accuracy: 0.01)
        let inputGrid = renderLayerAlphaGrid(inputBox, size: NSSize(width: 240, height: 44))
        let inputAlpha = alphaAt(x: 200, y: 30, grid: inputGrid)
        XCTAssertGreaterThan(inputAlpha, 90)
        XCTAssertLessThan(inputAlpha, 170, "InputBoxView rendered opaque (\(inputAlpha))")

        let manager = SplitPaneManager(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        manager.skinContext = skin
        let term = HoloscapeTerminalView(frame: NSRect(x: 0, y: 0, width: 320, height: 180))
        term.skinContext = skin
        let pane = SplitPaneView(paneId: UUID())
        pane.skinContext = skin
        pane.showContent(term)
        XCTAssertNil(pane.layer?.backgroundColor)
        XCTAssertNil(manager.layer?.backgroundColor)

        // Translucent gradient fills (as used in AetherGlyph/ValkyrieDeck sidebar.container)
        // composite alpha from gradient stops instead of falling back to opaque.
        let snap = ReactiveUniformSnapshot()
        var gradSurfaces = SkinContext.builtInDefaults(reactive: snap).allResolvedSurfacesForTesting
        var gradSidebar = SkinContext.defaultSurface(for: .sidebarContainer)
        gradSidebar.fill = .gradient(.vertical, [
            GradientStop(offset: 0, color: "#09131852"),
            GradientStop(offset: 1, color: "#060c105c"),
        ])
        gradSurfaces[.sidebarContainer] = gradSidebar
        sidebar.skinContext = SkinContext(surfaces: gradSurfaces, reactive: snap)
        let gradGrid = renderLayerAlphaGrid(sidebar, size: NSSize(width: 220, height: 240))
        let gradAlpha = alphaAt(x: 110, y: 180, grid: gradGrid)
        XCTAssertGreaterThan(gradAlpha, 60)
        XCTAssertLessThan(gradAlpha, 120)
    }

    func testMainWindowControllerPropagatesTranslucentSurfaceToShellTerminal() throws {
        _ = NSApplication.shared
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("SurfaceTranslucency-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let configService = ConfigService(configDir: tempRoot)
        configService.save(HoloscapeConfig.default)
        let controller = MainWindowController(channelManager: ChannelManager(configService: configService), configService: configService)
        defer {
            controller.window.close()
            controller.skinEngine.stopWatching()
        }
        let shell = controller.channelManager.createChannel(type: .shell, role: "Shell", workingDirectory: nil) { id, _, _, instanceNum, _ in
            ShellChannelController(id: id, instanceNumber: instanceNum)
        } as! ShellChannelController
        controller.configureChannelPresentation(shell)

        var translucentSurface = SkinContext.defaultSurface(for: .windowBackground)
        translucentSurface.fill = .color(translucentBg)
        controller.applySkin([.windowBackground: translucentSurface])
        let term = try XCTUnwrap(shell.contentView as? HoloscapeTerminalView)
        XCTAssertEqual(term.nativeBackgroundColor, translucentBg)
        XCTAssertFalse(term.isOpaque)

        controller.reloadSkin(named: "MercuryDeck")
        XCTAssertEqual(term.nativeBackgroundColor.hexString, "#121619")
        XCTAssertTrue(term.isOpaque)
    }

    func testBlurBackdropMaskImageDoesNotRetainFreeformIslandView() throws {
        weak var weakIsland: FreeformIslandView?
        var retainedMaskImage: NSImage?

        try autoreleasepool {
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let ctx = try XCTUnwrap(CGContext(
                data: nil,
                width: 8,
                height: 8,
                bitsPerComponent: 8,
                bytesPerRow: 32,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            let baseImage = try XCTUnwrap(ctx.makeImage())
            let sampler = AlphaHitSampler(baseImage: baseImage, logicalSize: CGSize(width: 200, height: 140))

            let desc = IslandDescriptor(
                rect: SkinRect(x: 10, y: 10, width: 120, height: 80),
                corner: 12,
                backdrop: .blur
            )
            let island = FreeformIslandView(role: "channels", descriptor: desc, alphaSampler: sampler)
            weakIsland = island
            island.layoutSubtreeIfNeeded()
            retainedMaskImage = island.backdropBlurViewForTesting?.maskImage
            XCTAssertNotNil(retainedMaskImage)
            _ = retainedMaskImage?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }

        withExtendedLifetime(retainedMaskImage) {
            XCTAssertNil(weakIsland, "backdropBlurView.maskImage closure must not retain FreeformIslandView")
        }
    }
}
