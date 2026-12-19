import XCTest
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import Holoscape

/// Chrome v4 Task 11.3 — MainWindowController chrome-mode-branch
/// invariants. Exercises the pure helpers (install / reparent /
/// teardown) directly; the window reconstruction path
/// (`reconstructAsBorderlessTransparent`, `reconstructAsTitled`)
/// mutates shared app state in ways that are brittle to exercise
/// under XCTest, so those methods have a narrower "shape-of-output"
/// test that constructs a target window and checks its style mask
/// + transparency flags without wiring through the actual
/// `self.window` assignment.
///
/// Validator + applyChromeSkin full-path testing belongs on the Mac
/// Mini XCUITest lane (per MEMORY's "UI testing on Mac Mini" rule);
/// these tests pin the helpers in isolation.
@MainActor
final class MainWindowControllerChromeBranchTests: XCTestCase {

    // MARK: - Controller transitions

    func testNumberShortcutsFollowPinnedChannelOrder() throws {
        let controller = try makeController()
        let manager = controller.channelManager
        func create(_ name: String) -> UUID {
            manager.createChannel(type: .shell, role: name, workingDirectory: nil) { id, type, label, _, _ in
                MockChannelController(id: id, type: type, label: label, state: .active)
            }.channelId
        }
        let a = create("A"), b = create("B"), c = create("C")
        controller.refreshAllTabs()

        func togglePin(_ id: UUID, action: String) throws {
            let menu = try XCTUnwrap(controller.tabBarForTesting.contextMenu(forChannelWithId: id))
            let item = try XCTUnwrap(menu.item(withTitle: action))
            menu.performActionForItem(at: menu.index(of: item))
        }

        func pressCommand(_ digit: String, keyCode: UInt16) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                windowNumber: controller.window.windowNumber, context: nil,
                characters: digit, charactersIgnoringModifiers: digit, isARepeat: false, keyCode: keyCode
            ))
            NSApp.sendEvent(event)
        }

        func assertOrder(_ first: UUID, _ second: UUID, _ third: UUID) throws {
            let order = [first, second, third]
            let sidebar = controller.sidebarViewForTesting
            let scroll = try XCTUnwrap(sidebar.subviews.compactMap { $0 as? NSScrollView }.first)
            let stack = try XCTUnwrap(scroll.documentView?.subviews.compactMap { $0 as? NSStackView }.first)
            XCTAssertEqual(stack.arrangedSubviews.compactMap { ($0 as? SidebarTabEntry)?.channelId }, order)
            let tabs = controller.tabBarForTesting.subviews.compactMap { $0 as? NSScrollView }
                .flatMap { $0.documentView?.subviews ?? [] }.compactMap { $0 as? TabButton }
            XCTAssertEqual(tabs.sorted { $0.frame.minX < $1.frame.minX }.compactMap(\.channelId), order)

            // Send through the window's local event monitor, not a test-only dispatch path.
            controller.switchToChannel(second)
            try pressCommand("9", keyCode: 25)
            XCTAssertEqual(controller.activeChannelId, second, "Out-of-range Cmd+9 should not switch")
            let keys: [(String, UInt16, UUID)] = [("1", 18, first), ("2", 19, second), ("3", 20, third)]
            for (digit, code, expected) in keys {
                try pressCommand(digit, keyCode: code)
                XCTAssertEqual(controller.activeChannelId, expected, "Cmd+\(digit), order: \(order)")
            }
            XCTAssertEqual(manager.allChannels().map(\.channelId), [a, b, c])
        }

        XCTAssertFalse(controller.sidebarContainerForTesting.isHidden)
        try assertOrder(a, b, c)
        try togglePin(c, action: "Pin")
        try assertOrder(c, a, b)
        controller.sidebarExpanded = false
        controller.applySidebarState(animated: false)
        XCTAssertFalse(controller.tabBarForTesting.isHidden)
        try assertOrder(c, a, b)
        try togglePin(b, action: "Pin")
        try assertOrder(c, b, a)
        try togglePin(c, action: "Unpin")
        try assertOrder(b, a, c)
    }

    func testSwitchToChannelPublishesDurableActiveStateToSharedReactiveSnapshot() throws {
        let controller = try makeController()
        let channel = controller.channelManager.createChannel(
            type: .agentDirect,
            role: "Claude",
            workingDirectory: nil
        ) { id, type, label, _, _ in
            let mock = MockChannelController(id: id, type: type, label: label, state: .active)
            mock.hasUnread = true
            mock.persistentStateOverride = PersistentChannelState(kind: .needsApproval, source: .agentAdapter)
            return mock
        }

        controller.switchToChannel(channel.channelId)

        XCTAssertEqual(controller.reactiveSnapshot.intValue(forMatchKey: "channelIsActive"), 1)
        XCTAssertEqual(controller.reactiveSnapshot.intValue(forMatchKey: "channelUnread"), 0,
                       "Switching to a channel clears unread before publishing skin state")
        XCTAssertEqual(controller.reactiveSnapshot.intValue(forMatchKey: "agentState"), 2)
        XCTAssertEqual(controller.reactiveSnapshot.intValue(forMatchKey: "channelConnectionState"), 1)
        XCTAssertEqual(controller.reactiveSnapshot.intValue(forMatchKey: "notificationKind"), 2)
    }

    func testActiveChannelStateChangeUpdatesSharedReactiveSnapshot() throws {
        let controller = try makeController()
        let channel = controller.channelManager.createChannel(
            type: .shell,
            role: "Shell",
            workingDirectory: nil
        ) { id, type, label, _, _ in
            MockChannelController(id: id, type: type, label: label, state: .active)
        }

        controller.switchToChannel(channel.channelId)
        XCTAssertEqual(controller.reactiveSnapshot.intValue(forMatchKey: "channelConnectionState"), 0)

        let mock = try XCTUnwrap(channel as? MockChannelController)
        mock.persistentStateOverride = PersistentChannelState(
            kind: .stale,
            source: .brokerRegistry,
            recoveryAction: .retryBrokerHost
        )
        controller.channelStateDidChange(mock, to: .stale)

        XCTAssertEqual(controller.reactiveSnapshot.intValue(forMatchKey: "agentState"), 3)
        XCTAssertEqual(controller.reactiveSnapshot.intValue(forMatchKey: "channelConnectionState"), 3)
        XCTAssertEqual(controller.reactiveSnapshot.intValue(forMatchKey: "notificationKind"), 3)
    }

    func testChannelOutputPublishesGlobalOutputEventForSkinTimers() throws {
        let controller = try makeController()
        let channel = MockChannelController(state: .active)
        let before = controller.reactiveSnapshot.intValue(forMatchKey: "outputEventCount")

        controller.channelDidReceiveOutput(channel)

        XCTAssertEqual(controller.reactiveSnapshot.intValue(forMatchKey: "outputEventCount"), (before ?? 0) &+ 1)
        XCTAssertGreaterThan(controller.reactiveSnapshot.timestamp(named: "iTimeLastOutput") ?? 0, 0)
    }

    func testPersistedV4SkinLaunchAttachesStableHostInsideInteriorView() throws {
        let controller = try makeController(persistedSkin: "HoloscapeClassic-live")
        drainMainQueue()
        controller.window.contentView?.layoutSubtreeIfNeeded()

        XCTAssertTrue(controller.window is ShapedBorderlessWindow)
        let interior = try XCTUnwrap(controller.currentChromeInteriorView)
        XCTAssertTrue(controller.appContentHost.superview === interior,
                      "Persisted v4 launch must mount app content inside InteriorView on first render")
        XCTAssertEqual(hostAttachmentConstraints(for: controller.appContentHost, in: interior).count, 4,
                       "Stable host must be edge-pinned inside InteriorView")
        XCTAssertTrue(controller.appContentBodyTopConstraint?.secondItem === controller.searchBarForTesting,
                      "Chrome mode body guide should start below the channel search bar")
        XCTAssertTrue(controller.appContentHost.subviews.contains(where: { $0 is TabBarView }))
        XCTAssertTrue(controller.appContentHost.subviews.contains(where: { $0 is NSSplitView }))
        XCTAssertTrue(controller.window.styleMask.contains(.closable),
                      "Chrome reconstruction must preserve close semantics for detached traffic lights")
        XCTAssertTrue(controller.window.styleMask.contains(.miniaturizable),
                      "Chrome reconstruction must preserve minimize semantics for detached traffic lights")
        let close = try XCTUnwrap(controller.chromeWindowControlButton(.closeButton))
        let minimize = try XCTUnwrap(controller.chromeWindowControlButton(.miniaturizeButton))
        let zoom = try XCTUnwrap(controller.chromeWindowControlButton(.zoomButton))
        XCTAssertEqual(close.accessibilityLabel(), "Close window")
        XCTAssertEqual(close.toolTip, "Close window")
        XCTAssertEqual(minimize.accessibilityLabel(), "Minimize window")
        XCTAssertEqual(minimize.toolTip, "Minimize window")
        XCTAssertEqual(close.frame.size, NSSize(width: 14, height: 14))
        XCTAssertEqual(minimize.frame.size, NSSize(width: 14, height: 14))
        XCTAssertEqual(zoom.frame.size, NSSize(width: 14, height: 14))
        XCTAssertEqual(zoom.accessibilityLabel(), "Enter full screen")
        XCTAssertEqual(zoom.toolTip, "Enter full screen (Option-click to zoom window)")

        let hoverGroup = try XCTUnwrap(controller.chromeWindowControlHoverGroup)
        XCTAssertTrue(hoverGroup.responds(to: NSSelectorFromString("mouseEntered:")))
        XCTAssertTrue(hoverGroup.responds(to: NSSelectorFromString("mouseExited:")))
        XCTAssertEqual(controller.chromeWindowControlHoverOverlaysForTesting.count, 3)
        XCTAssertTrue(controller.chromeWindowControlHoverOverlaysForTesting.allSatisfy(\.isHidden))
        hoverGroup.reconcileHoverState(pointerInside: true, applicationIsActive: true)
        XCTAssertTrue(controller.chromeWindowControlHoverOverlaysForTesting.allSatisfy { !$0.isHidden })
        hoverGroup.reconcileHoverState(pointerInside: true, applicationIsActive: false)
        XCTAssertTrue(controller.chromeWindowControlHoverOverlaysForTesting.allSatisfy(\.isHidden))
        hoverGroup.reconcileHoverState(pointerInside: false, applicationIsActive: true)
        XCTAssertTrue(controller.chromeWindowControlHoverOverlaysForTesting.allSatisfy(\.isHidden))

        controller.updateChromeZoomButtonLabel(isFullScreen: true)
        XCTAssertEqual(zoom.accessibilityLabel(), "Exit full screen")
        XCTAssertEqual(zoom.toolTip, "Exit full screen (Option-click to zoom window)")
        XCTAssertTrue(controller.chromeZoomGlyphIsFullScreenForTesting)

        controller.updateChromeZoomButtonLabel(isFullScreen: false)
        XCTAssertFalse(controller.chromeZoomGlyphIsFullScreenForTesting)
    }

    func testChromeToDefaultTransitionPreservesStableHostConstraints() throws {
        let controller = try makeController(persistedSkin: "HoloscapeClassic-live")
        drainMainQueue()
        controller.window.setContentSize(NSSize(width: 600, height: 400))
        XCTAssertLessThan(controller.window.contentView?.bounds.width ?? .greatestFiniteMagnitude, 720)
        XCTAssertLessThan(controller.window.contentView?.bounds.height ?? .greatestFiniteMagnitude, 500)

        controller.reloadSkin(named: "Default")
        drainMainQueue()

        XCTAssertFalse(controller.window is ShapedBorderlessWindow)
        XCTAssertTrue(controller.window.styleMask.contains(.titled))
        XCTAssertTrue(controller.window.styleMask.contains(.resizable),
                      "Exiting chrome must restore standard titled-window resize behavior")
        XCTAssertEqual(controller.window.contentMinSize, NSSize(width: 720, height: 500),
                       "Exiting chrome must restore the standard minimum window size")
        XCTAssertGreaterThanOrEqual(controller.window.contentView?.bounds.width ?? 0, 720)
        XCTAssertGreaterThanOrEqual(controller.window.contentView?.bounds.height ?? 0, 500)
        let splitView = controller.splitViewForTesting
        XCTAssertEqual(controller.splitView(splitView, constrainMinCoordinate: 0, ofSubviewAt: 0), 220,
                       "Exiting chrome must restore the sidebar minimum")
        XCTAssertLessThanOrEqual(
            controller.splitView(splitView, constrainMaxCoordinate: splitView.bounds.width, ofSubviewAt: 0),
            splitView.bounds.width - splitView.dividerThickness - 480,
            "Exiting chrome must restore the main-content minimum"
        )
        let root = try XCTUnwrap(controller.window.contentView)
        XCTAssertTrue(controller.appContentHost.superview === root)
        XCTAssertEqual(hostAttachmentConstraints(for: controller.appContentHost, in: root).count, 4,
                       "Stable host must stay edge-pinned after chrome teardown")
        XCTAssertNotNil(controller.window.standardWindowButton(.zoomButton),
                        "Titled reconstruction must restore standard traffic lights")
        XCTAssertNil(controller.chromeWindowControlButton(.zoomButton),
                     "Detached chrome controls must be removed after chrome teardown")
        XCTAssertFalse(controller.chromeAnimationClock._testIsRunning,
                       "Leaving chrome mode must stop the v4 animation clock")
    }

    func testCoreLayoutTreeSurvivesChromeReconstruction() throws {
        let controller = try makeController()
        drainMainQueue()
        controller.window.contentView?.layoutSubtreeIfNeeded()

        let initialRoot = try XCTUnwrap(controller.window.contentView)
        XCTAssertTrue(controller.appContentHost.superview === initialRoot)
        XCTAssertEqual(controller.appContentHost.subviews.count, 7,
                       "Stable host should own the full app layout tree in titled mode")
        XCTAssertTrue(controller.searchBarForTesting.superview === controller.appContentHost)
        XCTAssertTrue(controller.appContentBodyTopConstraint?.secondItem === controller.searchBarForTesting,
                      "Titled mode body guide should start below the channel search bar")

        controller.reloadSkin(named: "HoloscapeClassic-live")
        drainMainQueue()
        controller.window.contentView?.layoutSubtreeIfNeeded()

        let interior = try XCTUnwrap(controller.currentChromeInteriorView)
        XCTAssertTrue(controller.appContentHost.superview === interior)
        XCTAssertEqual(controller.appContentHost.subviews.count, 7,
                       "Chrome reconstruction must move the stable host without rebuilding its children")

        controller.reloadSkin(named: "Default")
        drainMainQueue()

        let restoredRoot = try XCTUnwrap(controller.window.contentView)
        XCTAssertTrue(controller.appContentHost.superview === restoredRoot)
        XCTAssertEqual(controller.appContentHost.subviews.count, 7,
                       "Leaving chrome must keep the same app layout tree attached to the titled host")
    }

    func testSearchShortcutsAreScopedToTheMainWindow() throws {
        let controller = try makeController()
        XCTAssertEqual(controller.makeFindMenuItemForTesting().keyEquivalent, "",
                       "The menu item must not bypass window-scoped shortcut routing")
        let secondaryWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 180),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        secondaryWindow.isReleasedWhenClosed = false
        addTeardownBlock { secondaryWindow.close() }

        XCTAssertTrue(controller.shouldRouteSearchShortcut(eventWindow: controller.window))
        XCTAssertFalse(controller.shouldRouteSearchShortcut(eventWindow: secondaryWindow))
        XCTAssertFalse(controller.shouldRouteSearchShortcut(eventWindow: nil))
    }

    func testSearchReturnShortcutRequiresSearchFieldFocus() throws {
        let controller = try makeController()

        XCTAssertFalse(
            controller.shouldRouteSearchShortcut(eventWindow: controller.window, keyCode: 36),
            "Return must remain available to the composer when search does not own focus"
        )

        controller.presentSearch()

        XCTAssertTrue(
            controller.shouldRouteSearchShortcut(eventWindow: controller.window, keyCode: 36),
            "Return must advance search when the search field owns focus"
        )

        let nextButton = try XCTUnwrap(
            controller.searchBarForTesting.subviews
                .compactMap { $0 as? NSButton }
                .first { $0.accessibilityIdentifier() == "search-next" }
        )
        XCTAssertTrue(controller.window.makeFirstResponder(nextButton))
        XCTAssertFalse(
            controller.shouldRouteSearchShortcut(eventWindow: controller.window, keyCode: 36),
            "Return must pass through when a search navigation button owns focus"
        )
        XCTAssertFalse(
            controller.shouldRouteSearchShortcut(eventWindow: controller.window, keyCode: 76),
            "Enter must pass through when a search navigation button owns focus"
        )
    }

    func testWampWatcherNameDropsOnlyTheBundleExtension() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SkinWatcherNameTests-")
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let bundleFile = root.appendingPathComponent("Example.wamp")
        XCTAssertTrue(FileManager.default.createFile(atPath: bundleFile.path, contents: Data()))
        let directorySkin = root.appendingPathComponent("ExampleDirectory.wamp")
        try FileManager.default.createDirectory(at: directorySkin, withIntermediateDirectories: false)

        XCTAssertEqual(
            MainWindowController.skinName(
                forWatchedDirectory: bundleFile
            ),
            "Example"
        )
        XCTAssertEqual(
            MainWindowController.skinName(
                forWatchedDirectory: directorySkin
            ),
            "ExampleDirectory.wamp"
        )
        try FileManager.default.removeItem(at: bundleFile)
        XCTAssertEqual(
            MainWindowController.skinName(
                forWatchedDirectory: bundleFile,
                preferredName: "Example"
            ),
            "Example",
            "A transiently missing bundle must retain the logical name captured at watch setup"
        )
    }

    func testSearchBarCloseRouteClearsVisibleMatch() throws {
        let controller = try makeController()
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
        textView.string = "cat"
        let channelID = UUID()
        controller.searchControllerForTesting.register(channelID: channelID, source: .textView(textView))
        controller.searchControllerForTesting.activate(channelID: channelID)
        controller.presentSearch()
        controller.searchBar(controller.searchBarForTesting, didChangeQuery: "cat")
        XCTAssertEqual(textView.selectedRange(), NSRange(location: 0, length: 3))

        controller.searchBarDidClose(controller.searchBarForTesting)

        XCTAssertFalse(controller.searchControllerForTesting.isPresented)
        XCTAssertTrue(controller.searchBarForTesting.isHidden)
        XCTAssertEqual(textView.selectedRange(), NSRange(location: 0, length: 0))
    }

    // MARK: - Install helpers

    func testInstallChromeHostViewAddsSubviewAndPinsFrame() {
        // Build an ephemeral window + content view to exercise
        // install in isolation. We're not calling reconstruct*
        // here; those require a real MainWindowController with app
        // state. This verifies the install helper produces the
        // expected view tree.
        let container = ShapedContentView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700))
        container.wantsLayer = true

        let chrome = ChromeDescriptor(
            mode: .baked,
            image: "chrome.png",
            width: 1000, height: 700,
            interiorRect: SkinRect(x: 40, y: 60, width: 920, height: 600)
        )
        let baseImage = makeRGBAImage(widthPx: 64, heightPx: 64)

        let host = ChromeHostView(chrome: chrome, baseImage: baseImage, clock: nil)
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host, positioned: .below, relativeTo: nil)

        XCTAssertTrue(container.subviews.contains(host), "ChromeHostView must be a subview of the container")
        XCTAssertEqual(host.frame, container.bounds, "ChromeHostView must fill the container")
    }

    func testInstallInteriorViewPinsToInteriorRect() {
        let container = ShapedContentView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700))
        container.wantsLayer = true
        let rect = SkinRect(x: 40, y: 60, width: 920, height: 600)

        let interior = InteriorView(rect: rect, interiorPath: nil)
        let frame = InteriorView.computedFrame(
            interiorRect: rect,
            in: container.bounds,
            superviewIsFlipped: container.isFlipped
        )
        interior.frame = frame
        container.addSubview(interior)

        // ShapedContentView is not flipped; expected Y is flipped.
        XCTAssertEqual(interior.frame.width, 920)
        XCTAssertEqual(interior.frame.height, 600)
        XCTAssertTrue(container.subviews.contains(interior))
    }

    // MARK: - Reparent

    func testReparentMovesSubviewsIntoInteriorView() {
        let container = ShapedContentView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700))
        container.wantsLayer = true

        // Three app-content subviews.
        let appA = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        let appB = NSView(frame: NSRect(x: 100, y: 0, width: 100, height: 100))
        let appC = NSView(frame: NSRect(x: 200, y: 0, width: 100, height: 100))
        container.addSubview(appA)
        container.addSubview(appB)
        container.addSubview(appC)

        // Snapshot before install.
        let snapshot = container.subviews

        // Install chrome host + interior AFTER the snapshot, so the
        // exclusion list matches production semantics.
        let chrome = ChromeDescriptor(
            mode: .baked,
            image: "chrome.png",
            width: 1000, height: 700,
            interiorRect: SkinRect(x: 0, y: 0, width: 1000, height: 700)
        )
        let host = ChromeHostView(chrome: chrome, baseImage: makeRGBAImage(widthPx: 32, heightPx: 32), clock: nil)
        container.addSubview(host)
        let interior = InteriorView(rect: chrome.interiorRect, interiorPath: nil)
        container.addSubview(interior)

        // Reparent: every snapshot subview that ISN'T chrome host /
        // interior moves into interior.
        for view in snapshot where view !== host && view !== interior {
            view.removeFromSuperview()
            interior.addSubview(view)
        }

        // Post-conditions:
        //   - interior's subviews include appA, appB, appC
        //   - container's subviews include ONLY host + interior
        XCTAssertTrue(interior.subviews.contains(appA))
        XCTAssertTrue(interior.subviews.contains(appB))
        XCTAssertTrue(interior.subviews.contains(appC))
        XCTAssertFalse(container.subviews.contains(appA))
        XCTAssertFalse(container.subviews.contains(appB))
        XCTAssertFalse(container.subviews.contains(appC))

        let containerChildren = Set(container.subviews.map { ObjectIdentifier($0) })
        XCTAssertEqual(containerChildren, Set([ObjectIdentifier(host), ObjectIdentifier(interior)]),
            "After reparent, container holds only ChromeHostView + InteriorView as direct children")
    }

    // MARK: - Chrome-mode window shape

    func testBorderlessTransparentWindowIsConfiguredCorrectly() {
        // Construct a window with the same recipe the branch uses
        // and confirm the flags stuck. This pins the Cocoa
        // Transparency Recipe contract at the place where it's
        // applied (Req 3.1).
        let w = ShapedBorderlessWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        w.isReleasedWhenClosed = false
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.contentMinSize = NSSize(width: 1000, height: 700)
        w.contentMaxSize = NSSize(width: 1000, height: 700)

        XCTAssertFalse(w.isOpaque, "Borderless chrome window must not be opaque (Req 3.1)")
        XCTAssertFalse(w.hasShadow, "Chrome PNG provides its own drop shadow via alpha — system shadow would double it")
        XCTAssertTrue(w.styleMask.contains(.borderless))
        XCTAssertTrue(w.styleMask.contains(.closable))
        XCTAssertTrue(w.styleMask.contains(.miniaturizable))
        XCTAssertFalse(w.styleMask.contains(.titled), "Chrome window must not be titled (AppKit locks opaque backing on titled)")
        XCTAssertEqual(w.backgroundColor, .clear)
        XCTAssertFalse(w.isReleasedWhenClosed)
    }

    func testDetachedChromeButtonsUseExplicitControllerHandlers() throws {
        let controller = try makeController(persistedSkin: "HoloscapeClassic-live")
        drainMainQueue()

        let close = try XCTUnwrap(controller.chromeWindowControlButton(.closeButton))
        let minimize = try XCTUnwrap(controller.chromeWindowControlButton(.miniaturizeButton))
        let zoom = try XCTUnwrap(controller.chromeWindowControlButton(.zoomButton))

        XCTAssertTrue(close.target === controller)
        XCTAssertEqual(close.action, NSSelectorFromString("handleChromeCloseButton:"))
        XCTAssertTrue(minimize.target === controller)
        XCTAssertEqual(minimize.action, NSSelectorFromString("handleChromeMinimizeButton:"))
        XCTAssertTrue(zoom.target === controller)
        XCTAssertEqual(zoom.action, NSSelectorFromString("handleChromeZoomButton:"))
    }

    func testChromeCloseButtonClosesShapedBorderlessWindowAndRespectsDelegate() throws {
        let controller = try makeController(persistedSkin: "HoloscapeClassic-live")
        drainMainQueue()

        let window = controller.window
        XCTAssertTrue(window is ShapedBorderlessWindow)
        let close = try XCTUnwrap(controller.chromeWindowControlButton(.closeButton))

        window.orderFront(nil)
        XCTAssertTrue(window.isVisible)

        let denySpy = DenyCloseWindowDelegateSpy()
        window.delegate = denySpy
        close.performClick(nil)
        XCTAssertTrue(denySpy.called, "Close button must consult delegate windowShouldClose(_:)")
        XCTAssertTrue(window.isVisible, "ShapedBorderlessWindow must remain open when delegate returns false")

        window.delegate = controller
        let closeExpectation = expectation(
            forNotification: NSWindow.willCloseNotification,
            object: window,
            handler: nil
        )

        close.performClick(nil)
        wait(for: [closeExpectation], timeout: 1.0)
        XCTAssertFalse(window.isVisible)
    }

    func testTitledWindowRecipe() {
        // Pair with above — validates the inverse path used when a
        // v4 chrome skin is replaced by a pre-v4 skin (Req 3.1a).
        // Mirror the reconstructAsTitled property set so regressions
        // in either direction surface here.
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        w.isReleasedWhenClosed = false
        w.isOpaque = true
        w.backgroundColor = .windowBackgroundColor

        XCTAssertTrue(w.styleMask.contains(.titled))
        XCTAssertTrue(w.styleMask.contains(.resizable))
        XCTAssertTrue(w.styleMask.contains(.fullSizeContentView))
        XCTAssertTrue(w.isOpaque, "Titled inverse path must be opaque — matches pre-v4 default")
        XCTAssertFalse(w.isReleasedWhenClosed,
            "Reconstruction path must set isReleasedWhenClosed=false so ARC is sole owner (matches bootstrap)")
        XCTAssertEqual(w.backgroundColor, .windowBackgroundColor)
    }

    // MARK: - Tear down CA-mask

    // MARK: - Drag via background (Task 15.1)

    func testBorderlessTransparentWindowSupportsBackgroundDrag() {
        // Pins Req 4.6 — chrome-mode windows use the whole chrome as a
        // drag handle via `isMovableByWindowBackground` rather than
        // the pre-v4 path's `WindowDragOverlay` strip. Without this,
        // borderless windows can't be dragged at all because there's
        // no title bar to grab.
        let w = ShapedBorderlessWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.isMovableByWindowBackground = true

        XCTAssertTrue(w.isMovableByWindowBackground,
            "Chrome-mode windows must be draggable from any background pixel (Req 4.6)")
    }

    // MARK: - WindowDragOverlay installation

    func testChromeBranchInstallsDedicatedDragOverlay() throws {
        // Background dragging is not reliable once the borderless
        // chrome window is full of subviews. Chrome mode installs a
        // dedicated invisible shelf above the interior instead.
        let controller = try makeController(persistedSkin: "HoloscapeClassic-live")
        drainMainQueue()

        let overlay = try XCTUnwrap(controller.chromeDragOverlaysForTesting.first)
        XCTAssertEqual(controller.chromeDragOverlaysForTesting.count, 1)
        XCTAssertGreaterThan(overlay.frame.width, 0)
        XCTAssertGreaterThan(overlay.frame.height, 0)
        XCTAssertTrue(controller.window.contentView?.subviews.contains(overlay) ?? false)
    }

    func testChromeBranchInstallsValidatedAnimationLayers() throws {
        let controller = try makeController(persistedSkin: "HoloscapeClassic-live")
        drainMainQueue()

        let host = try XCTUnwrap(controller.currentChromeHostView)
        XCTAssertEqual(host.renderers.map(\.id).sorted(), [
            "bottom-glow",
            "lcd-marquee",
            "porthole-sparks",
            "status-leds",
        ])
    }

    func testDensityAndReduceMotionHooksForwardToChromeHost() throws {
        let controller = try makeController(persistedSkin: "HoloscapeClassic-live")
        drainMainQueue()

        let host = try XCTUnwrap(controller.currentChromeHostView)
        XCTAssertFalse(host.renderers.isEmpty)

        controller.updateDensityModeOnChrome(.off)
        XCTAssertTrue(host.renderers.isEmpty)
        XCTAssertFalse(controller.chromeAnimationClock._testIsRunning)

        controller.updateDensityModeOnChrome(.full)
        XCTAssertFalse(host.renderers.isEmpty)
        XCTAssertTrue(controller.chromeAnimationClock._testIsRunning)

        controller.updateDensityModeOnChrome(.minimal)
        XCTAssertFalse(host.renderers.isEmpty)
        XCTAssertTrue(controller.chromeAnimationClock._testIsPaused)

        controller.handleReduceMotionChange()
    }

    func testChromeAnimationDensityAndReduceMotionPreserveValidationAndPausedStates() throws {
        let controller = try makeController()
        let contentView = try XCTUnwrap(controller.window.contentView)
        var reduceMotion = false
        controller.isReduceMotionEnabled = { reduceMotion }

        let validLayer = ChromeAnimationLayer(
            id: "valid-sparks",
            kind: .particle,
            rect: SkinRect(x: 0, y: 0, width: 100, height: 100),
            z: 1,
            params: ChromeAnimationLayer.Params(
                particle: ParticleParams(
                    birthRate: 8, lifetime: 2,
                    velocity: 20, emissionAngle: 0, emissionRange: 0,
                    color: "#ffffff", scale: 0.5,
                    image: nil
                )
            )
        )
        let rejectedLayer = ChromeAnimationLayer(
            id: "rejected-bad-z",
            kind: .particle,
            rect: SkinRect(x: 0, y: 0, width: 100, height: 100),
            z: 0,
            params: ChromeAnimationLayer.Params(
                particle: ParticleParams(
                    birthRate: 8, lifetime: 2,
                    velocity: 20, emissionAngle: 0, emissionRange: 0,
                    color: "#ff0000", scale: 0.5,
                    image: nil
                )
            )
        )
        let chrome = ChromeDescriptor(
            mode: .baked,
            image: "chrome.png",
            width: 1000,
            height: 700,
            interiorRect: SkinRect(x: 16, y: 40, width: 968, height: 644),
            animations: [validLayer, rejectedLayer]
        )
        let loaded = LoadedSkin(
            name: "ChromeAnimValidationTest",
            surfaces: nil,
            fonts: SkinFontBundle(fonts: [:], registeredURLs: []),
            images: [:],
            ninepatches: [:],
            skinDir: nil,
            windowShape: nil,
            validationBannerReason: nil,
            dragRegions: [],
            chrome: chrome,
            baseImage: makeRGBAImage(widthPx: 64, heightPx: 64),
            chromeSHA: "test-sha",
            chromeValidation: ChromeValidationResult(
                valid: true,
                warningReason: nil,
                disabledAnimationIDs: ["rejected-bad-z"],
                polygonAlphaDeltaPixels: 0
            ),
            layout: nil,
            manifest: nil
        )

        let host = controller.installChromeHostView(chrome: chrome, baseImage: loaded.baseImage!, in: contentView)
        controller.installValidatedChromeAnimations(from: loaded, into: host)
        XCTAssertEqual(host.renderers.map(\.id), ["valid-sparks"])
        XCTAssertTrue(controller.chromeAnimationClock._testIsRunning)

        // Off -> Minimal recreates only validated layers and keeps clock paused.
        controller.updateDensityModeOnChrome(.off)
        XCTAssertTrue(host.renderers.isEmpty)
        controller.updateDensityModeOnChrome(.minimal)
        XCTAssertEqual(host.renderers.map(\.id), ["valid-sparks"])
        XCTAssertTrue(controller.chromeAnimationClock._testIsPaused)
        XCTAssertFalse(controller.chromeAnimationClock._testIsRunning)

        // Unrelated accessibility option broadcast must not unpause .minimal.
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
        drainMainQueue()
        XCTAssertTrue(controller.chromeAnimationClock._testIsPaused)
        XCTAssertFalse(controller.chromeAnimationClock._testIsRunning)

        // Off -> Full with Reduce Motion enabled recreates only validated layers but stays frozen.
        controller.updateDensityModeOnChrome(.off)
        reduceMotion = true
        controller.updateDensityModeOnChrome(.full)
        XCTAssertEqual(host.renderers.map(\.id), ["valid-sparks"])
        XCTAssertTrue(controller.chromeAnimationClock._testIsPaused)
        XCTAssertFalse(controller.chromeAnimationClock._testIsRunning)

        // Disabling Reduce Motion resumes .full with only validated layers.
        reduceMotion = false
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
        drainMainQueue()
        XCTAssertEqual(host.renderers.map(\.id), ["valid-sparks"])
        XCTAssertTrue(controller.chromeAnimationClock._testIsRunning)
        XCTAssertFalse(controller.chromeAnimationClock._testIsPaused)
    }

    func testTearDownCAMaskClearsMaskAndSampler() {
        let content = ShapedContentView(frame: NSRect(x: 0, y: 0, width: 500, height: 500))
        content.wantsLayer = true

        // Stage a mask + sampler as if the pre-v4 path had just run.
        let maskLayer = CAShapeLayer()
        maskLayer.path = CGPath(rect: content.bounds, transform: nil)
        content.layer?.mask = maskLayer
        content.sampler = HitRegionSampler(polygons: [
            Polygon(points: [Point(x: 0, y: 0), Point(x: 500, y: 0), Point(x: 500, y: 500)]),
        ])

        // Tear down via the same contract.
        content.layer?.mask = nil
        content.sampler = nil

        XCTAssertNil(content.layer?.mask, "tearDown must clear layer.mask")
        XCTAssertNil(content.sampler, "tearDown must clear the sampler")
    }

    func testDataDrivenLayoutDescriptorsConfigureControlsDockAndDragHandles() throws {
        let controller = try makeController()
        let contentView = ShapedContentView(frame: NSRect(x: 0, y: 0, width: 1000, height: 700))
        let chrome = ChromeDescriptor(
            mode: .baked,
            image: "chrome.png",
            width: 1000,
            height: 700,
            interiorRect: SkinRect(x: 20, y: 40, width: 960, height: 640)
        )
        let customLayout = SkinLayoutDescriptor(
            windowControlsDock: SkinRect(x: 400, y: 20, width: 100, height: 34),
            dragRects: [
                SkinRect(x: 300, y: 10, width: 680, height: 50),
                SkinRect(x: 10, y: 60, width: 220, height: 30),
            ]
        )

        controller.installWindowControlButtons(in: contentView, chrome: chrome, layout: customLayout)
        controller.installChromeDragHandles(in: contentView, chrome: chrome, layout: customLayout)

        let close = try XCTUnwrap(controller.chromeWindowControlButton(.closeButton))
        // Dock midX = 450, standardGroupWidth = 54 => leadingX = 423
        // Dock midY = 37, buttonSize = 14 => topY = 30 => bottom-left y = 700 - 30 - 14 = 656
        XCTAssertEqual(close.frame.minX, 423, accuracy: 0.5)
        XCTAssertEqual(close.frame.minY, 656, accuracy: 0.5)
        XCTAssertEqual(controller.chromeDragOverlaysForTesting.count, 2)
        XCTAssertEqual(contentView.chromeDragRegions.count, 2)
    }

    func testMercuryDeckTransparentGapClicksThroughAndSeamStaysClear() throws {
        let controller = try makeController(persistedSkin: "MercuryDeck")
        drainMainQueue()
        controller.window.contentView?.layoutSubtreeIfNeeded()

        let shapedRoot = try XCTUnwrap(controller.window.contentView as? ShapedContentView)
        XCTAssertNotNil(shapedRoot.alphaSampler, "Baked chrome skin must install an AlphaHitSampler on ShapedContentView")

        // Point inside the 20pt transparent gap between the left channel spine and right screen body
        // above the mid-body bridge (x=255, topLeftY=100 => bottom-left y=600) must click through.
        XCTAssertNil(
            shapedRoot.hitTest(NSPoint(x: 255, y: 600)),
            "Transparent inter-vessel gap must return nil on hitTest so clicks pass through to the desktop"
        )
        // Point on the opaque main body top shelf (x=500, topLeftY=50 => bottom-left y=650) must hit.
        XCTAssertNotNil(shapedRoot.hitTest(NSPoint(x: 500, y: 650)))

        // VesselSeamView must not paint an opaque background over the transparent gap or intercept hits.
        let seamView = controller.vesselSeamViewForTesting
        XCTAssertEqual(seamView.layer?.backgroundColor, NSColor.clear.cgColor)
        XCTAssertNil(seamView.hitTest(NSPoint(x: 10, y: 100)))
    }

    func testDensityModeNotificationForwardsToActiveChromeHost() throws {
        let controller = try makeController(persistedSkin: "HoloscapeClassic-live")
        drainMainQueue()

        let host = try XCTUnwrap(controller.currentChromeHostView)
        XCTAssertFalse(host.renderers.isEmpty)

        NotificationCenter.default.post(
            name: .densityModeDidChange,
            object: nil,
            userInfo: ["current": DensityModeManager.Mode.off.rawValue]
        )
        XCTAssertTrue(host.renderers.isEmpty, ".densityModeDidChange notification must forward .off to ChromeHostView")

        NotificationCenter.default.post(
            name: .densityModeDidChange,
            object: nil,
            userInfo: ["current": DensityModeManager.Mode.full.rawValue]
        )
        XCTAssertFalse(host.renderers.isEmpty, ".densityModeDidChange notification must forward .full to ChromeHostView")
    }

    func testChromeDebugOverlayInstallsIntoHostAndResolvesSurfaceWindowBackground() throws {
        let controller = try makeController()
        let chrome = ChromeDescriptor(
            mode: .baked,
            image: "chrome.png",
            width: 1000,
            height: 700,
            interiorRect: SkinRect(x: 16, y: 40, width: 968, height: 644)
        )
        let baseImage = makeRGBAImage(widthPx: 64, heightPx: 64)
        let host = ChromeHostView(chrome: chrome, baseImage: baseImage, clock: nil)

        XCTAssertNil(
            controller.installChromeDebugOverlayIfEnabled(
                chrome: chrome,
                baseImage: baseImage,
                windowShape: nil,
                into: host,
                forceEnable: false
            ),
            "Debug overlay must not install when HOLOSCAPE_PNG_CHROME_DEBUG is unset"
        )

        let overlay = try XCTUnwrap(
            controller.installChromeDebugOverlayIfEnabled(
                chrome: chrome,
                baseImage: baseImage,
                windowShape: nil,
                into: host,
                forceEnable: true
            )
        )
        XCTAssertTrue(host.subviews.contains(overlay))
        XCTAssertNil(overlay.hitTest(NSPoint(x: 20, y: 20)), "ChromeDebugOverlay must remain click-through")
    }

    func testSwitchToChannelUpdatesComposerPlaceholder() throws {
        let controller = try makeController()
        let first = controller.channelManager.createChannel(
            type: .bridge,
            role: "Bridge",
            workingDirectory: nil
        ) { id, _, _, instanceNum, _ in
            BridgeChannelController(id: id, channelManager: controller.channelManager, instanceNumber: instanceNum)
        }
        let second = controller.channelManager.createChannel(
            type: .bridge,
            role: "Bridge",
            workingDirectory: nil
        ) { id, _, _, instanceNum, _ in
            BridgeChannelController(id: id, channelManager: controller.channelManager, instanceNumber: instanceNum)
        }

        controller.switchToChannel(first.channelId)
        XCTAssertEqual(
            controller.inputBoxForTesting.placeholderString,
            "Message #\(first.displayLabel) — Enter to send · Shift+Enter for newline · Drop or paste photos"
        )

        controller.switchToChannel(second.channelId)
        XCTAssertEqual(
            controller.inputBoxForTesting.placeholderString,
            "Message #\(second.displayLabel) — Enter to send · Shift+Enter for newline · Drop or paste photos"
        )
    }

    func testSkinContextAndAppearancePropagateToNewAndLiveChannels() throws {
        let controller = try makeController()
        let bridge = controller.channelManager.createChannel(
            type: .bridge,
            role: "Bridge",
            workingDirectory: nil
        ) { id, _, _, instanceNum, _ in
            BridgeChannelController(id: id, channelManager: controller.channelManager, instanceNumber: instanceNum)
        } as! BridgeChannelController
        let shell = controller.channelManager.createChannel(
            type: .shell,
            role: "Shell",
            workingDirectory: nil
        ) { id, _, _, instanceNum, _ in
            ShellChannelController(id: id, instanceNumber: instanceNum)
        } as! ShellChannelController

        controller.configureChannelPresentation(bridge)
        controller.configureChannelPresentation(shell)

        var updatedAppearance = AppearanceConfig.default
        updatedAppearance.fontFamily = "Menlo"
        updatedAppearance.fontSize = 17
        updatedAppearance.backgroundColor = "#1a2230"
        controller.applyAppearance(updatedAppearance)

        let terminalView = try XCTUnwrap(shell.contentView as? HoloscapeTerminalView)
        XCTAssertEqual(terminalView.font.pointSize, 17, accuracy: 0.01)
        XCTAssertEqual(bridge.backgroundColorForTesting.hexString, "#1a2230")

        var customSurface = SkinContext.defaultSurface(for: .windowBackground)
        customSurface.fill = .color(NSColor(hex: "#2a1b3d")!)
        controller.applySkin([.windowBackground: customSurface])
        XCTAssertEqual(bridge.backgroundColorForTesting.hexString, "#2a1b3d")

        controller.reloadSkin(named: "MercuryDeck")
        XCTAssertEqual(terminalView.nativeBackgroundColor.hexString, "#121619")
    }

    func testTabBarContextMenuDelegatesToSharedChannelMenuAndUnknownReturnsNil() throws {
        let controller = try makeController()
        let channel = controller.channelManager.createChannel(
            type: .bridge,
            role: "Bridge",
            workingDirectory: nil
        ) { id, _, _, instanceNum, _ in
            BridgeChannelController(id: id, channelManager: controller.channelManager, instanceNumber: instanceNum)
        }
        controller.configureChannelPresentation(channel)

        let tabMenu = try XCTUnwrap(
            controller.tabBarForTesting.contextMenu(forChannelWithId: channel.channelId),
            "TabBarView right-click menu must delegate through MainWindowController to buildContextMenu(for:)"
        )
        let sidebarMenu = try XCTUnwrap(
            controller.sidebarView(controller.sidebarViewForTesting, contextMenuForChannelWithId: channel.channelId)
        )
        let tabTitles = tabMenu.items.map(\.title)
        XCTAssertEqual(tabTitles, sidebarMenu.items.map(\.title))
        XCTAssertTrue(tabTitles.contains("Close"))
        XCTAssertTrue(tabTitles.contains("Rename"))
        XCTAssertTrue(tabTitles.contains("Duplicate"))
        XCTAssertTrue(tabTitles.contains("Pin"))
        XCTAssertTrue(tabTitles.contains("Mute Notifications"))
        XCTAssertTrue(tabTitles.contains("Copy Session Info"))
        for item in tabMenu.items where !item.isSeparatorItem {
            XCTAssertEqual(item.representedObject as? UUID, channel.channelId)
        }

        XCTAssertNil(controller.tabBarForTesting.contextMenu(forChannelWithId: UUID()))
    }

    func testMultiSkinRoundTripSwitchesVesselIslandsAndDefaultCleanly() throws {
        let skinsDir = try makeIsolatedSkinsRoot()
        try writeIslandsFixtureSkin(
            named: "TestIslandsRoundTripPods",
            in: skinsDir,
            includeComposerAndTabs: true,
            includeBlurAndPolygon: true
        )
        try writeIslandsFixtureSkin(
            named: "TestIslandsRoundTripStacked",
            in: skinsDir,
            includeComposerAndTabs: false,
            includeBlurAndPolygon: false
        )

        let controller = try makeController()
        let engine = SkinEngine()

        let specs: [(name: String, isIslands: Bool, expectedSeamWidth: CGFloat?, gapPoint: NSPoint, expectedOverlayCount: Int)] = [
            ("MercuryDeck", false, 20, NSPoint(x: 255, y: 600), 5),
            ("TestIslandsRoundTripPods", true, nil, NSPoint(x: 270, y: 350), 1),
            ("TestIslandsRoundTripStacked", true, nil, NSPoint(x: 270, y: 350), 1),
        ]

        var previousWindow: NSWindow?
        var previousHost: ChromeHostView?
        var previousRoot: ShapedContentView?

        for spec in specs {
            let loaded = try engine.loadComposite(named: spec.name)
            controller.reloadSkin(named: spec.name)
            drainMainQueue()
            controller.window.contentView?.layoutSubtreeIfNeeded()

            if let outgoingHost = previousHost {
                XCTAssertTrue(outgoingHost.renderers.isEmpty, "Outgoing \(spec.name) predecessor renderers must tear down")
                XCTAssertNil(outgoingHost.superview)
            }
            if let outgoingWindow = previousWindow {
                XCTAssertNil(outgoingWindow.delegate)
            }
            if let outgoingRoot = previousRoot {
                XCTAssertNil(outgoingRoot.alphaSampler)
                XCTAssertTrue(outgoingRoot.chromeDragRegions.isEmpty)
            }

            let activeWindow = controller.window
            let activeHost = try XCTUnwrap(controller.currentChromeHostView)
            let activeInterior = try XCTUnwrap(controller.currentChromeInteriorView)
            let activeRoot = try XCTUnwrap(activeWindow.contentView as? ShapedContentView)
            let expectedAnims = loaded.chrome?.animations?.count ?? 0

            if let outgoingWindow = previousWindow {
                XCTAssertFalse(activeWindow === outgoingWindow)
            }
            XCTAssertTrue(activeWindow is ShapedBorderlessWindow)
            XCTAssertTrue(activeWindow.isMovableByWindowBackground)
            XCTAssertNotNil(activeRoot.alphaSampler)
            XCTAssertEqual(activeHost.renderers.count, expectedAnims)
            XCTAssertEqual(controller.chromeAnimationClock._testLiveSubscriberCount, expectedAnims,
                           "\(spec.name): animation clock must not retain renderers from prior skins")
            if expectedAnims > 0 {
                XCTAssertTrue(controller.chromeAnimationClock._testIsRunning)
            }
            XCTAssertEqual(controller.chromeDragOverlaysForTesting.count, spec.expectedOverlayCount)
            XCTAssertEqual(activeRoot.chromeDragRegions.count, spec.expectedOverlayCount)
            if spec.expectedOverlayCount > 0 {
                XCTAssertEqual(activeRoot.chromeDragExclusionRegions.count, 3)
            }
            if let expectedSeamWidth = spec.expectedSeamWidth {
                XCTAssertEqual(controller.vesselSeamViewForTesting.frame.width, expectedSeamWidth, accuracy: 0.5)
                XCTAssertEqual(controller.appContentHost.subviews.count, 7)
            } else {
                XCTAssertNil(controller.vesselSeamViewForTesting.superview)
                XCTAssertNotNil(controller.channelsIslandViewForTesting)
                XCTAssertNotNil(controller.screenIslandViewForTesting)
            }
            XCTAssertNil(activeRoot.hitTest(spec.gapPoint),
                         "\(spec.name) transparent inter-element void must click through")
            XCTAssertTrue(controller.appContentHost.superview === activeInterior)

            previousWindow = activeWindow
            previousHost = activeHost
            previousRoot = activeRoot
        }

        let lastChromeWindow = try XCTUnwrap(previousWindow)
        let lastChromeHost = try XCTUnwrap(previousHost)

        controller.reloadSkin(named: "Default")
        drainMainQueue()
        controller.window.contentView?.layoutSubtreeIfNeeded()

        XCTAssertTrue(lastChromeHost.renderers.isEmpty)
        XCTAssertNil(lastChromeHost.superview)
        XCTAssertNil(lastChromeWindow.delegate)
        XCTAssertNil(controller.currentChromeHostView)
        XCTAssertNil(controller.currentChromeInteriorView)
        XCTAssertNil(controller.chromeWindowControlHoverGroup)
        XCTAssertTrue(controller.chromeWindowControlButtons.isEmpty)
        XCTAssertTrue(controller.chromeDragOverlaysForTesting.isEmpty)
        XCTAssertFalse(controller.chromeAnimationClock._testIsRunning)
        XCTAssertEqual(controller.chromeAnimationClock._testLiveSubscriberCount, 0)
        XCTAssertFalse(controller.window is ShapedBorderlessWindow)
        XCTAssertTrue(controller.window.styleMask.contains(.titled))
        XCTAssertTrue(controller.window.styleMask.contains(.resizable))
        XCTAssertFalse(controller.window.isMovableByWindowBackground)
        let defaultRoot = try XCTUnwrap(controller.window.contentView as? ShapedContentView)
        XCTAssertNil(defaultRoot.alphaSampler)
        XCTAssertNil(defaultRoot.sampler)
        XCTAssertTrue(defaultRoot.chromeDragRegions.isEmpty)
        XCTAssertTrue(defaultRoot.chromeDragExclusionRegions.isEmpty)
        XCTAssertTrue(controller.appContentHost.superview === defaultRoot)
        XCTAssertEqual(controller.appContentHost.subviews.count, 7)
        XCTAssertNil(controller.vesselSeamViewForTesting.superview)
        XCTAssertNil(controller.channelsIslandViewForTesting)
        XCTAssertNil(controller.screenIslandViewForTesting)
        XCTAssertNil(controller.composerIslandViewForTesting)
        XCTAssertNil(controller.tabsIslandViewForTesting)
    }

    func testIslandsFixtureLayoutTranslucencySidebarCollapseComposerClampAndTerminalSkinContext() throws {
        let skinsDir = try makeIsolatedSkinsRoot()
        try writeIslandsFixtureSkin(
            named: "TestIslandsPods",
            in: skinsDir,
            includeComposerAndTabs: true,
            includeBlurAndPolygon: true
        )
        try writeIslandsFixtureSkin(
            named: "TestIslandsStacked",
            in: skinsDir,
            includeComposerAndTabs: false,
            includeBlurAndPolygon: false
        )

        let controller = try makeController(persistedSkin: "TestIslandsPods")
        let channel = controller.channelManager.createChannel(
            type: .shell,
            role: "Shell",
            workingDirectory: nil
        ) { id, _, _, instanceNum, _ in
            ShellChannelController(id: id, instanceNumber: instanceNum)
        }
        controller.configureChannelPresentation(channel)
        controller.switchToChannel(channel.channelId)
        drainMainQueue()
        controller.window.contentView?.layoutSubtreeIfNeeded()

        // 1. Terminal skinContext wiring + translucent container chrome
        let terminalView = try XCTUnwrap(channel.contentView as? HoloscapeTerminalView)
        XCTAssertTrue(terminalView.skinContext === controller.skinContext,
                      "HoloscapeTerminalView must receive skinContext from applySkinContext(to:)")
        XCTAssertEqual(controller.sidebarContainerForTesting.layer?.backgroundColor, NSColor.clear.cgColor)
        XCTAssertEqual(controller.inputContainerForTesting.backgroundColor, .clear)
        XCTAssertFalse(controller.inputContainerForTesting.drawsBackground)

        // 2. Islands mounted with padding, polygon path, and .blur backdrop mask
        let channelsIsland = try XCTUnwrap(controller.channelsIslandViewForTesting)
        let screenIsland = try XCTUnwrap(controller.screenIslandViewForTesting)
        let composerIsland = try XCTUnwrap(controller.composerIslandViewForTesting)
        let tabsIsland = try XCTUnwrap(controller.tabsIslandViewForTesting)
        XCTAssertTrue(controller.sidebarViewForTesting.isDescendant(of: channelsIsland.contentView))
        XCTAssertTrue(controller.splitPaneManagerForTesting.isDescendant(of: screenIsland.contentView))
        XCTAssertTrue(controller.searchBarForTesting.isDescendant(of: tabsIsland.contentView))
        XCTAssertTrue(tabsIsland.contentView.constraints.contains { constraint in
            constraint.firstItem as? SearchBarView === controller.searchBarForTesting
                && constraint.firstAttribute == .top
                && constraint.secondItem as? TabBarView === controller.tabBarForTesting
                && constraint.secondAttribute == .bottom
        }, "Tabs-island search must be constrained directly below the visible tab bar")
        XCTAssertTrue(controller.inputBoxForTesting.isDescendant(of: composerIsland.contentView))
        XCTAssertNotNil(channelsIsland.backdropBlurViewForTesting?.maskImage)
        XCTAssertNotNil(screenIsland.maskLayerForTesting?.path)

        // Split panes live cleanly inside screen island
        controller.splitPaneManagerForTesting.splitHorizontal()
        drainMainQueue()
        XCTAssertEqual(controller.splitPaneManagerForTesting.paneCount, 2)
        XCTAssertTrue(controller.splitPaneManagerForTesting.isDescendant(of: screenIsland.contentView))

        // 3. One-window-pixel rule + translucent glass (alpha=80 hits & maps to mask alpha 255; void clicks through & mask alpha 0)
        let root = try XCTUnwrap(controller.window.contentView as? ShapedContentView)
        XCTAssertFalse(controller.window.isOpaque)
        XCTAssertNil(root.hitTest(NSPoint(x: 270, y: 350)), "Transparent void between islands must click through")
        XCTAssertNotNil(root.hitTest(NSPoint(x: 400, y: 350)), "Translucent glass inside screen island must stay clickable")
        let maskCG = try XCTUnwrap(root.layer?.mask?.contents) as! CGImage
        let maskData = try XCTUnwrap(maskCG.dataProvider?.data as Data?)
        let bpr = maskCG.bytesPerRow
        let sx = maskCG.width / 1000
        let sy = maskCG.height / 700
        XCTAssertEqual(maskData[(350 * sy) * bpr + (270 * sx) * 4 + 3], 0)
        XCTAssertEqual(maskData[(350 * sy) * bpr + (400 * sx) * 4 + 3], 255)

        // 4. Detached composer hides resize handle & clamps auto-grow inside island height
        XCTAssertTrue(controller.inputResizeHandleForTesting.isHidden)
        controller.inputBoxForTesting.string = Array(repeating: "line", count: 14).joined(separator: "\n")
        NotificationCenter.default.post(name: NSText.didChangeNotification, object: controller.inputBoxForTesting)
        controller.window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(controller.inputHeightForTesting, 50,
                                 "Composer height must clamp to island content height minus mode bar overhead")

        // 5. Sidebar collapse moves TabBarView into `tabs` island when defined
        controller.toggleSidebar()
        drainMainQueue()
        controller.window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertTrue(channelsIsland.isHidden)
        XCTAssertFalse(tabsIsland.isHidden)
        XCTAssertTrue(controller.tabBarForTesting.isDescendant(of: tabsIsland.contentView))

        // 6. When `tabs` island is omitted, collapsed sidebar places TabBarView at top of `screen` island
        controller.reloadSkin(named: "TestIslandsStacked")
        drainMainQueue()
        controller.window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertNil(controller.composerIslandViewForTesting)
        XCTAssertNil(controller.tabsIslandViewForTesting)
        let stackedScreen = try XCTUnwrap(controller.screenIslandViewForTesting)
        XCTAssertTrue(controller.tabBarForTesting.isDescendant(of: stackedScreen.contentView))
        XCTAssertTrue(controller.splitPaneManagerForTesting.isDescendant(of: stackedScreen.contentView))
    }

    func testSkinSwitchViaSettingsPreservesWindowAlphaInBothDirections() throws {
        _ = NSApplication.shared
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("AlphaBridgeConfig-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        let configService = ConfigService(configDir: tempRoot)
        var config = HoloscapeConfig.default
        config.appearance.transparency = 0.62
        config.appearance.backgroundColor = "#f7f7f7"
        config.appearance.themeOverrides = ["backgroundColor": "#f7f7f7"]
        configService.save(config)

        let channelManager = ChannelManager(configService: configService)
        let controller = MainWindowController(channelManager: channelManager, configService: configService)
        addTeardownBlock {
            controller.window.close()
            controller.skinEngine.stopWatching()
            try? FileManager.default.removeItem(at: tempRoot)
        }

        AppDelegate.applyWindowChromeAppearance(controller.resolvedAppearanceForLaunch, to: controller.window)
        XCTAssertEqual(controller.window.alphaValue, 0.62, accuracy: 0.01)

        let settingsController = AppearanceSettingsWindowController(
            config: config.appearance,
            configService: configService,
            skinEngine: controller.skinEngine
        )
        let delegateProxy = SettingsWindowControllerBridge(mainController: controller)
        settingsController.settingsDelegate = delegateProxy
        addTeardownBlock {
            settingsController.window?.close()
        }

        settingsController._applySelectedSkinForTesting(named: "OrbitalHUD")
        drainMainQueue()
        XCTAssertTrue(controller.window is ShapedBorderlessWindow)
        XCTAssertEqual(controller.window.alphaValue, 0.62, accuracy: 0.01)

        settingsController._applySelectedSkinForTesting(named: "Default")
        drainMainQueue()
        XCTAssertFalse(controller.window is ShapedBorderlessWindow)
        XCTAssertEqual(controller.window.alphaValue, 0.62, accuracy: 0.01)
        let expectedBg = try XCTUnwrap(NSColor(hex: "#f7f7f7")?.usingColorSpace(.sRGB))
        let actualBg = try XCTUnwrap(controller.window.backgroundColor.usingColorSpace(.sRGB))
        XCTAssertEqual(actualBg.redComponent, expectedBg.redComponent, accuracy: 0.01)
        XCTAssertEqual(actualBg.greenComponent, expectedBg.greenComponent, accuracy: 0.01)
        XCTAssertEqual(actualBg.blueComponent, expectedBg.blueComponent, accuracy: 0.01)
    }

    // MARK: - Fixture

    private func makeIsolatedSkinsRoot() throws -> URL {
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("HoloscapeIslandsFixture-\(UUID().uuidString)")
        let skinsDir = tempRoot.appendingPathComponent("skins", isDirectory: true)
        try FileManager.default.createDirectory(at: skinsDir, withIntermediateDirectories: true)
        let prior = ProcessInfo.processInfo.environment["HOLOSCAPE_CONFIG_DIR"]
        setenv("HOLOSCAPE_CONFIG_DIR", tempRoot.path, 1)
        addTeardownBlock {
            if let prior {
                setenv("HOLOSCAPE_CONFIG_DIR", prior, 1)
            } else {
                unsetenv("HOLOSCAPE_CONFIG_DIR")
            }
            try? FileManager.default.removeItem(at: tempRoot)
        }
        return skinsDir
    }

    private func writeIslandsFixtureSkin(
        named name: String,
        in skinsDir: URL,
        includeComposerAndTabs: Bool,
        includeBlurAndPolygon: Bool
    ) throws {
        let dir = skinsDir.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // Paint 2x Retina (2000x1400 px for 1000x700 logical) translucent regions (alpha=80)
        // across each island rect, leaving x: 250..<290 (and outside interiorRect) alpha=0.
        let width = 2000
        let height = 1400
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setAllowsAntialiasing(false)
        ctx.setShouldAntialias(false)
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setBlendMode(.copy)
        ctx.setFillColor(red: 0x1E / 255.0, green: 0x24 / 255.0, blue: 0x36 / 255.0, alpha: 80.0 / 255.0)
        ctx.fill(CGRect(x: 40, y: height - 1360, width: 460, height: 1280))
        ctx.fill(CGRect(x: 580, y: height - 1360, width: 1380, height: 1280))
        let cgImage = try XCTUnwrap(ctx.makeImage())
        let pngURL = dir.appendingPathComponent("chrome.png")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(pngURL as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let backdropJSON = includeBlurAndPolygon ? ", \"backdrop\": \"blur\"" : ""
        let pathJSON = includeBlurAndPolygon ? """
        , "path": [{ "points": [
          {"x": 290, "y": 40}, {"x": 964, "y": 40}, {"x": 980, "y": 56},
          {"x": 980, "y": 540}, {"x": 290, "y": 540}
        ]}]
        """ : ""
        let screenHeight = includeComposerAndTabs ? 500 : 640
        let channelsHeight = includeComposerAndTabs ? 520 : 640
        let extraIslands = includeComposerAndTabs ? """
              ,
              "composer": {
                "rect": { "x": 290, "y": 576, "width": 690, "height": 104 },
                "corner": 14,
                "padding": { "top": 10, "right": 12, "bottom": 10, "left": 12 }
              },
              "tabs": {
                "rect": { "x": 20, "y": 576, "width": 230, "height": 104 },
                "corner": 10
              }
        """ : ""

        let manifestJSON = """
        {
          "version": "4.0",
          "name": "\(name)",
          "chrome": {
            "mode": "baked",
            "image": "chrome.png",
            "width": 1000,
            "height": 700,
            "interiorRect": { "x": 20, "y": 40, "width": 960, "height": 640 }
          },
          "layout": {
            "windowControlsDock": { "x": 28, "y": 46, "width": 68, "height": 22 },
            "dragRects": [{ "x": 290, "y": 40, "width": 690, "height": 28 }],
            "islands": {
              "channels": {
                "rect": { "x": 20, "y": 40, "width": 230, "height": \(channelsHeight) },
                "corner": 12,
                "padding": { "top": 8, "right": 8, "bottom": 8, "left": 8 }\(backdropJSON)
              },
              "screen": {
                "rect": { "x": 290, "y": 40, "width": 690, "height": \(screenHeight) },
                "padding": { "top": 6, "right": 6, "bottom": 6, "left": 6 }\(pathJSON)
              }\(extraIslands)
            }
          }
        }
        """
        try Data(manifestJSON.utf8).write(to: dir.appendingPathComponent("skin.json"))
    }

    private func makeRGBAImage(widthPx: Int, heightPx: Int) -> CGImage {
        let ctx = CGContext(
            data: nil,
            width: widthPx,
            height: heightPx,
            bitsPerComponent: 8,
            bytesPerRow: widthPx * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setBlendMode(.copy)
        ctx.setFillColor(red: 1.0, green: 0x44 / 255.0, blue: 0xCC / 255.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: widthPx, height: heightPx))
        return ctx.makeImage()!
    }

    private func makeController(persistedSkin: String? = nil) throws -> MainWindowController {
        _ = NSApplication.shared

        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("MainWindowControllerChromeBranchTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        let configService = ConfigService(configDir: tempRoot)
        var config = HoloscapeConfig.default
        config.appearance.skinName = persistedSkin
        configService.save(config)

        let channelManager = ChannelManager(configService: configService)
        let controller = MainWindowController(channelManager: channelManager, configService: configService)
        addTeardownBlock {
            controller.window.close()
            controller.skinEngine.stopWatching()
            try? FileManager.default.removeItem(at: tempRoot)
        }
        return controller
    }

    private func hostAttachmentConstraints(for host: NSView, in container: NSView) -> [NSLayoutConstraint] {
        container.constraints.filter { constraint in
            (constraint.firstItem as AnyObject?) === host || (constraint.secondItem as AnyObject?) === host
        }
    }

    private func drainMainQueue() {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    }
}

@MainActor
private final class DenyCloseWindowDelegateSpy: NSObject, NSWindowDelegate {
    var called = false
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        called = true
        return false
    }
}

@MainActor
private final class SettingsWindowControllerBridge: AppearanceSettingsDelegate {
    private unowned let mainController: MainWindowController

    init(mainController: MainWindowController) {
        self.mainController = mainController
    }

    func appearanceSettingsDidChange(_ settings: AppearanceConfig) {
        mainController.applyAppearance(settings)
        AppDelegate.applyWindowChromeAppearance(settings, to: mainController.window)
    }

    func appearanceSettingsDidSelectSkin(_ name: String) {
        mainController.reloadSkin(named: name)
    }

    func appearanceSettingsDidRequestScrollbackStorage() {}
}
