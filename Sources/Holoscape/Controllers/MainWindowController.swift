import AppKit

enum WorkspaceResizeContract {
    static let minimumSidebarWidth: CGFloat = 220
    static let minimumMainContentWidth: CGFloat = 480
    static let standardDividerWidth: CGFloat = 1
    static let minimumSplitWidth = minimumSidebarWidth + standardDividerWidth + minimumMainContentWidth
    static let minimumWindowContentSize = NSSize(width: max(720, minimumSplitWidth), height: 500)

    static func supportsWorkspace(width: CGFloat) -> Bool {
        width >= minimumSplitWidth
    }
}

@MainActor
class MainWindowController: NSObject, NSWindowDelegate, @preconcurrency NSSplitViewDelegate,
    TabBarViewDelegate, SidebarViewDelegate, SessionLauncherDelegate,
    InputBoxViewDelegate, ChannelControllerDelegate, NotificationChannelSwitchDelegate,
    SplitPaneManagerDelegate, ChromeRegionManagerDelegate, SkinEngineFileWatcherDelegate,
    SearchBarDelegate,
    InputResizeHandleViewDelegate {

    enum UnifiedLauncherAction: Equatable {
        case shell
        case agentOAuthDraft
        case agentAPIKeyDraft
        case agentOAuth(AgentChannelPromptResult)
        case agentAPIKey(AgentChannelPromptResult)
        case groupChat
        case bridge
        case profile(SessionProfile)
        case sessionProfile(String)
    }

    struct AgentChannelPromptResult: Equatable {
        let workingDirectory: URL
        let label: String
    }

    /// Amplify Task 5.3 makes this reassignable so shaped-window
    /// transitions can swap the underlying `NSWindow` instance without
    /// breaking every caller that reads `.window`. Outside the shape-
    /// transition path this is still effectively a let — no other
    /// code reassigns it.
    var window: NSWindow
    let channelManager: ChannelManager
    let configService: ConfigService
    private var profileManager: SessionProfileManager?
    internal var sessionLaunchErrorPresenter: (Error, NSWindow) -> Void = { error, window in
        let alert = NSAlert()
        alert.messageText = "Session Not Configured"
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.beginSheetModal(for: window)
    }
    private(set) var channelMutationEnabled = true
    var unavailableInputFocusChannelID: UUID?
    weak var unavailableInputFocusResponder: NSResponder?

    func setChannelMutationEnabled(_ enabled: Bool) {
        channelMutationEnabled = enabled
        inputRecoveryButton.isEnabled = enabled
    }

    let splitView = NSSplitView()
    let sidebarContainer = NSView()
    let rightPane = NSView()
    let rightPaneContentHost = NSView()
    let channelVesselView = ChannelVesselView(frame: .zero)
    let rightPaneVesselContainer = NSView()
    let screenVesselView = ScreenVesselView(frame: .zero)
    let vesselSeamView = VesselSeamView(frame: .zero)
    let appContentHost = NSView()
    let sessionLauncher = SessionLauncherView(frame: .zero)
    let sidebarView = SidebarView(frame: .zero)
    let tabBar = TabBarView(frame: .zero)
    let searchBar = SearchBarView(frame: .zero)
    let channelOutputSearchController = ChannelOutputSearchController()
    var tabBarHeightConstraint: NSLayoutConstraint?
    var tabBarLeadingConstraint: NSLayoutConstraint?
    var searchBarHeightConstraint: NSLayoutConstraint?
    var tabBarHostConstraints: [NSLayoutConstraint] = []
    var rightPaneContentLayoutConstraints: [NSLayoutConstraint] = []
    private var appContentHostConstraints: [NSLayoutConstraint] = []
    weak var appContentHostContainer: NSView?
    let appContentBodyGuide = NSLayoutGuide()
    private var appContentBodyGuideConstraints: [NSLayoutConstraint] = []
    var appContentBodyTopConstraint: NSLayoutConstraint?
    var sidebarLegacyConstraints: [NSLayoutConstraint] = []
    var sidebarVesselConstraints: [NSLayoutConstraint] = []
    var rightPaneLegacyConstraints: [NSLayoutConstraint] = []
    var rightPaneVesselConstraints: [NSLayoutConstraint] = []
    var rightPaneVesselInnerConstraints: [NSLayoutConstraint] = []
    var islandsConstraints: [NSLayoutConstraint] = []
    var channelsIslandView: FreeformIslandView?
    var screenIslandView: FreeformIslandView?
    var composerIslandView: FreeformIslandView?
    var tabsIslandView: FreeformIslandView?
    var activeIslandsDescriptor: SkinIslandsDescriptor?
    var activeSkinLayout: SkinLayoutDescriptor?
    var currentAppearance: AppearanceConfig
    var resolvedAppearanceForLaunch: AppearanceConfig { currentAppearance }
    weak var currentChromeHostView: ChromeHostView?
    weak var currentChromeInteriorView: InteriorView?
    var acceptedChromeAnimations: [ChromeAnimationLayer] = []
    var chromeDensityMode: DensityModeManager.Mode = .full
    var isReduceMotionEnabled: () -> Bool = {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    var chromeWindowControlButtons: [NSWindow.ButtonType: NSButton] = [:]
    var chromeWindowControlHoverGroup: ChromeWindowControlHoverGroup?
    var chromeDragOverlays: [WindowDragOverlay] = []
    let splitPaneManager = SplitPaneManager(frame: .zero)

    // MARK: - Amplify shape state (Task 5)

    let shapedWindowController = ShapedWindowController()
    var currentWindowShape: ResolvedWindowShape?
    var currentDragRegionTracker: DragRegionTracker?
    var currentDragRegionsNominal: [ResolvedDragRegion] = []
    weak var currentDragOverlay: WindowDragOverlay?

    let inputBox: InputBoxView
    let inputContainer: NSScrollView
    let composerModeControl: NSSegmentedControl
    let inputUnavailableView = NSView()
    let inputUnavailableLabel = NSTextField(labelWithString: "")
    let inputRecoveryButton = NSButton(title: "", target: nil, action: nil)
    let inputResizeHandle = InputResizeHandleView(frame: .zero)
    let composerStates = ComposerChannelStateStore()

    // External chrome bands — decorative strips around the window content
    // area that a skin can paint graphics into (Winamp-style). Default
    // size is zero in both axes; skin engine inflates them at load time
    // in a later task. Existence here means a skin's `surfaces.top.*`
    // etc. have real NSViews + layers to paint into.
    private let topChromeBand = NSView()
    private let rightChromeBand = NSView()
    private let bottomChromeBand = NSView()
    private let leftChromeBand = NSView()
    private var topChromeBandHeight: NSLayoutConstraint?
    private var rightChromeBandWidth: NSLayoutConstraint?
    private var bottomChromeBandHeight: NSLayoutConstraint?
    private var leftChromeBandWidth: NSLayoutConstraint?

    /// Expanded size for external chrome bands (pre-skin default).
    /// Zero today because no skin paints them yet; when skins define
    /// band backgrounds, the skin engine will set the non-zero size.
    /// Keeping this as a named constant documents the extension point.
    private let externalBandDefaultExpandedSize: CGFloat = 0

    private(set) var activeChannelId: UUID?
    private var cachedShader: CompiledShader?
    var sidebarExpanded: Bool = true
    private let regionManager: ChromeRegionManager
    let densityModeManager: DensityModeManager
    let animationEngine: AnimationEngine
    let chromeAnimationClock = SharedAnimationClock()
    let reactiveSnapshot = ReactiveUniformSnapshot()
    var skinContext: SkinContext
    let skinEngine = SkinEngine()
    var currentFontBundle: SkinFontBundle = SkinFontBundle(fonts: [:], registeredURLs: [])
    var pendingReloadWorkItem: DispatchWorkItem?
    var watchedSkinName: String?
    private var windowFrameSaveWorkItem: DispatchWorkItem?
    private var lastNormalWindowFrame: NSRect = .zero
    private var isWindowInFullScreen = false
    private var reconstructedWindowDroppedFullScreenStyle = false
    var isReconstructingWindow = false
    private var windowReconstructionReleaseWorkItem: DispatchWorkItem?
    private let readerModeController = ReaderModeController()

    private weak var densityFullMenuItem: NSMenuItem?
    private weak var densityMinimalMenuItem: NSMenuItem?
    private weak var densityOffMenuItem: NSMenuItem?

    nonisolated(unsafe) private var elapsedTimeTimer: Timer?
    private var notificationService: NotificationService?
    let historyBuffer = HistoryBuffer()
    weak var apiServer: HoloscapeAPIServer?
    let bugReportService = BugReportService()
    var bugReportDialog: BugReportDialog?
    let launchTime = Date()
    var inputHeightConstraint: NSLayoutConstraint?
    var inputResizeHandleHeightConstraint: NSLayoutConstraint?
    var userInputPanelHeight: CGFloat?
    let inputMinHeight: CGFloat = 56
    let inputMaxHeight: CGFloat = 220
    let inputResizeHandleHeight: CGFloat = 10

    /// Coalesces multiple refreshAllTabs() calls into a single
    /// layout pass at the end of the current run loop cycle.
    private var refreshScheduled: Bool = false

    /// Coalesces saveState() calls — waits 1s after last request before writing.
    private var saveStateWorkItem: DispatchWorkItem?

    let sidebarWidth: CGFloat = 220
    let launcherHeight: CGFloat = 36
    static let minimumSidebarContentWidth = WorkspaceResizeContract.minimumSidebarWidth
    static let minimumMainContentWidth = WorkspaceResizeContract.minimumMainContentWidth
    static let minimumWindowContentSize = WorkspaceResizeContract.minimumWindowContentSize
    static let defaultWindowFrame = NSRect(x: 100, y: 100, width: 1000, height: 700)

    internal var activeSkinLayoutForTesting: SkinLayoutDescriptor? { activeSkinLayout }
    internal var channelVesselViewForTesting: ChannelVesselView { channelVesselView }
    internal var screenVesselViewForTesting: ScreenVesselView { screenVesselView }
    internal var vesselSeamViewForTesting: VesselSeamView { vesselSeamView }
    internal var sidebarContainerForTesting: NSView { sidebarContainer }
    internal var rightPaneForTesting: NSView { rightPane }
    internal var rightPaneContentHostForTesting: NSView { rightPaneContentHost }
    internal var sessionLauncherForTesting: SessionLauncherView { sessionLauncher }
    internal var sidebarViewForTesting: SidebarView { sidebarView }
    internal var tabBarForTesting: TabBarView { tabBar }
    internal var searchBarForTesting: SearchBarView { searchBar }
    internal var searchControllerForTesting: ChannelOutputSearchController { channelOutputSearchController }
    internal func makeFindMenuItemForTesting() -> NSMenuItem { makeFindMenuItem() }
    internal func shouldRouteSearchShortcut(eventWindow: NSWindow?) -> Bool {
        eventWindow === window
    }
    internal func shouldRouteSearchShortcut(eventWindow: NSWindow?, keyCode: UInt16) -> Bool {
        guard shouldRouteSearchShortcut(eventWindow: eventWindow) else { return false }
        guard keyCode == 36 || keyCode == 76 else { return true }
        return searchBar.searchFieldOwnsFocus(in: eventWindow)
    }
    internal func flushWindowFrameSaveForTesting() {
        windowFrameSaveWorkItem?.perform()
    }
    internal func beginWindowReconstruction() {
        windowReconstructionReleaseWorkItem?.cancel()
        windowReconstructionReleaseWorkItem = nil
        reconstructedWindowDroppedFullScreenStyle = isWindowEffectivelyFullScreen
        isReconstructingWindow = true
    }
    internal func endWindowReconstruction() {
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.isReconstructingWindow = false
            self.windowReconstructionReleaseWorkItem = nil
        }
        windowReconstructionReleaseWorkItem = item
        DispatchQueue.main.async(execute: item)
    }
    internal func finishWindowReconstructionForTesting() {
        windowReconstructionReleaseWorkItem?.perform()
    }
    internal var inputResizeHandleForTesting: InputResizeHandleView { inputResizeHandle }
    internal var inputBoxForTesting: InputBoxView { inputBox }
    internal var inputContainerForTesting: NSScrollView { inputContainer }
    internal var composerModeControlForTesting: NSSegmentedControl { composerModeControl }
    internal var inputUnavailableViewForTesting: NSView { inputUnavailableView }
    internal var inputUnavailableLabelForTesting: NSTextField { inputUnavailableLabel }
    internal var inputRecoveryButtonForTesting: NSButton { inputRecoveryButton }
    internal var chromeWindowControlHoverOverlaysForTesting: [NSView] {
        chromeWindowControlHoverGroup?.overlays ?? []
    }
    internal var chromeZoomGlyphIsFullScreenForTesting: Bool {
        chromeWindowControlHoverGroup?.zoomGlyphIsFullScreen ?? false
    }
    internal func setComposerDraftForTesting(_ draft: String, channelId: UUID) {
        composerStates.updateDraft(draft, for: channelId)
        if activeChannelId == channelId {
            inputBox.replaceComposerText(draft)
        }
    }
    internal func composerStateForTesting(channelId: UUID) -> ComposerChannelState {
        composerStates.state(for: channelId)
    }
    internal var chromeDragOverlaysForTesting: [WindowDragOverlay] { chromeDragOverlays }
    internal var splitPaneManagerForTesting: SplitPaneManager { splitPaneManager }
    internal var splitViewForTesting: NSSplitView { splitView }
    internal var channelsIslandViewForTesting: FreeformIslandView? { channelsIslandView }
    internal var screenIslandViewForTesting: FreeformIslandView? { screenIslandView }
    internal var composerIslandViewForTesting: FreeformIslandView? { composerIslandView }
    internal var tabsIslandViewForTesting: FreeformIslandView? { tabsIslandView }
    internal var inputHeightForTesting: CGFloat { inputHeightConstraint?.constant ?? inputMinHeight }

    private static func visibleFrameForRestoration(persisted: PersistedWindowFrame?) -> CGRect? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return nil }

        if let persisted {
            let saved = persisted.cgRect
            if saved.width.isFinite, saved.height.isFinite,
               saved.minX.isFinite, saved.minY.isFinite,
               saved.maxX.isFinite, saved.maxY.isFinite,
               let matchingScreen = screens.first(where: { $0.visibleFrame.intersects(saved) }) {
                return matchingScreen.visibleFrame
            }
        }
        return NSScreen.main?.visibleFrame ?? screens[0].visibleFrame
    }

    init(
        channelManager: ChannelManager,
        configService: ConfigService,
        restoreVisibleFrame: CGRect? = nil
    ) {
        self.channelManager = channelManager
        self.configService = configService

        // Create window
        let windowRect = Self.defaultWindowFrame
        self.window = NSWindow(
            contentRect: windowRect,
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        // NSWindow defaults `isReleasedWhenClosed` to true for
        // programmatically-constructed windows. Combined with Swift ARC,
        // that causes a double-release when reconstructWindow swaps
        // windows and `oldWindow.close()` runs — AppKit-scheduled
        // _NSWindowTransformAnimation.dealloc then lands on a zombie.
        // See ReaderModeController.swift and BugReportDialog.swift for
        // the same clear elsewhere in the codebase.
        self.window.isReleasedWhenClosed = false
        self.window.contentMinSize = Self.minimumWindowContentSize
        // Swap in ShapedContentView as the content view from the start.
        // With a nil sampler, `hitTest` delegates to `super.hitTest` and
        // behaves identically to a plain NSView — no behavior change
        // for non-shaped skins. Establishing the type here means the
        // view survives reconstructWindow's content-view migration
        // (Amplify Task 7) without having to re-parent subviews
        // against a different class.
        self.window.contentView = ShapedContentView(frame: NSRect(origin: .zero, size: windowRect.size))

        // Create input box
        self.inputContainer = NSScrollView(frame: NSRect(x: 0, y: 0, width: 1000, height: 40))
        self.inputBox = InputBoxView(frame: inputContainer.contentView.bounds)
        self.composerModeControl = NSSegmentedControl(labels: ["Composer", "Raw Terminal"], trackingMode: .selectOne, target: nil, action: nil)
        inputContainer.documentView = inputBox
        inputContainer.drawsBackground = false
        inputContainer.backgroundColor = .clear
        inputContainer.contentView.drawsBackground = false
        inputContainer.borderType = .noBorder
        inputContainer.wantsLayer = true
        inputContainer.layer?.isOpaque = false
        inputContainer.setAccessibilityElement(false)
        inputBox.isVerticallyResizable = true
        inputBox.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        composerModeControl.segmentStyle = .rounded
        composerModeControl.setAccessibilityElement(true)
        composerModeControl.setAccessibilityRole(.radioGroup)
        composerModeControl.setAccessibilityIdentifier("composer-mode-toggle")
        composerModeControl.setAccessibilityLabel("Input mode")
        composerModeControl.setAccessibilityHelp("Composer: Enter sends · Shift-Enter adds a line. Raw Terminal: keystrokes go directly to the terminal.")
        composerModeControl.setAccessibilityValue("Composer")
        composerModeControl.toolTip = "Composer: Enter sends · Shift-Enter adds a line"
        inputUnavailableView.isHidden = true
        inputUnavailableView.setAccessibilityElement(true)
        inputUnavailableView.setAccessibilityRole(.group)
        inputUnavailableView.setAccessibilityIdentifier("input-unavailable-state")
        inputUnavailableLabel.alignment = .center
        inputUnavailableLabel.lineBreakMode = .byWordWrapping
        inputUnavailableLabel.maximumNumberOfLines = 2
        inputRecoveryButton.setAccessibilityIdentifier("input-recovery-button")
        inputBox.textContainer?.widthTracksTextView = true

        // Load config and restore the internal sidebar's expanded/collapsed
        // state. `sidebarExpanded` is an INTERNAL-section field — it controls
        // the in-panel left nav, not the external chrome band. External
        // chrome bands (top/right/bottom/left decorative strips around the
        // whole window) are managed separately via ChromeRegionManager.
        let config = configService.load()
        let visibleFrame = restoreVisibleFrame
            ?? Self.visibleFrameForRestoration(persisted: config.windowFrame)
            ?? windowRect
        let restoredFrame = WindowGeometry.restoredFrame(
            persisted: config.windowFrame,
            visibleFrame: visibleFrame,
            defaultFrame: windowRect
        )
        self.window.setFrame(restoredFrame, display: false)
        self.lastNormalWindowFrame = restoredFrame
        self.sidebarExpanded = config.sidebarExpanded ?? true
        self.currentAppearance = config.appearance

        self.regionManager = ChromeRegionManager(configService: configService)
        // Card #6027 — construct the shared AnimationEngine BEFORE
        // DensityModeManager so the manager can hold a weak ref to
        // it at init time. The reverse reference (engine →
        // manager) is wired right after super.init because it
        // requires `self` to be fully initialized. The engine
        // itself is harmless to use before that wiring — it just
        // means `densityModeManager?.shouldAnimate()` reads nil
        // and defaults to "allow animation," which is what the
        // engine already does for no-density-manager contexts.
        self.animationEngine = AnimationEngine(
            hostView: self.window.contentView,
            densityModeManager: nil
        )
        self.densityModeManager = DensityModeManager(
            configService: configService,
            animationEngine: self.animationEngine
        )
        // Amplify Task 11.6 — wire the density manager into the
        // ambient sprite-rendering gate so `SkinContext.applyFill`
        // honors density `.minimal` without a per-call parameter.
        SkinContext.ambientDensityManager = self.densityModeManager
        self.skinContext = SkinContext.builtInDefaults(reactive: self.reactiveSnapshot)

        super.init()

        searchBar.searchDelegate = self
        composerModeControl.target = self
        composerModeControl.action = #selector(composerModeControlChanged(_:))
        inputRecoveryButton.target = self
        inputRecoveryButton.action = #selector(recoverActiveChannelInput(_:))
        inputResizeHandle.resizeDelegate = self

        // Card #6027 — close the reverse wire (engine → manager).
        // The engine consults `shouldAnimate()` on every animate call;
        // without this the engine would animate regardless of density.
        self.animationEngine.densityModeManager = self.densityModeManager

        // Hand each migrated chrome view the current skin context so
        // their colors come from `SkinContext.currentState(for:)` rather
        // than hardcoded constants. SplitPaneView instances are created
        // inside SplitPaneManager; they get wired through that bridge
        // in `setupLayout` via `splitPaneManager.skinContext = ...`.
        tabBar.skinContext = skinContext
        sidebarView.skinContext = skinContext
        inputBox.skinContext = skinContext
        sessionLauncher.skinContext = skinContext
        splitPaneManager.skinContext = skinContext

        self.regionManager.delegate = self

        // Wire the skin engine's file-watcher delegate to self. The
        // launch-time reloadSkin below will call startWatching to begin
        // the actual FSEventStream; before that call the delegate is
        // still set so a racing file-watcher event can't fire into a
        // nil delegate.
        self.skinEngine.fileWatcherDelegate = self
        self.skinEngine.densityModeManager = self.densityModeManager

        // Update density menu checkmarks whenever mode changes.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(densityModeDidChange(_:)),
            name: .densityModeDidChange,
            object: nil
        )

        // Card #6037 — rebuild the shape mask, hit sampler, and drag
        // tracker whenever the window resizes so polygons authored in
        // skin-nominal coordinates follow the live content-view bounds.
        // `NSWindow.didResizeNotification` fires on every resize step;
        // the handler short-circuits when no shape is active.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidResizeForShape(_:)),
            name: NSWindow.didResizeNotification,
            object: nil
        )

        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(accessibilityDisplayOptionsDidChange(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )

        // --shader launch argument overrides config (used by UI tests)
        let shaderPath: String?
        if let idx = CommandLine.arguments.firstIndex(of: "--shader"),
           idx + 1 < CommandLine.arguments.count {
            shaderPath = CommandLine.arguments[idx + 1]
        } else {
            shaderPath = config.appearance.customShaderPath
        }
        recompileShader(path: shaderPath)

        window.delegate = self
        window.title = "Holoscape"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isOpaque = false
        window.collectionBehavior.insert(.fullScreenPrimary)

        setupLayout()
        setupKeyboardShortcuts()

        // If the user had a non-Default skin selected at last quit, load
        // it now so the chrome reflects the persisted choice. reloadSkin
        // internally calls applySkin → applyWindowSurfaces, so the window
        // background gets painted correctly in one pass. On failure
        // (missing skin dir, malformed JSON) we log and fall through to
        // the Default branch below; reloadSkin is intentionally
        // silent-on-error so a bad skin folder never prevents launch.
        if let persistedSkin = config.appearance.skinName, persistedSkin != "Default" {
            reloadSkin(named: persistedSkin)
        } else {
            // Default path: no skin surfaces to inject, so paint the
            // window chrome from built-in defaults directly.
            applyWindowSurfaces()
        }

        tabBar.tabDelegate = self
        sidebarView.sidebarDelegate = self
        sessionLauncher.launcherDelegate = self
        inputBox.inputDelegate = self
        splitPaneManager.splitDelegate = self

        window.makeFirstResponder(inputBox)

        // Defer layout-dependent state application until after setupLayout.
        // Internal sidebar state restores via applySidebarState; external
        // chrome band state restores via regionManager.restoreState (which
        // drives the delegate to set constraint constants on each band).
        DispatchQueue.main.async { [self] in
            self.applySidebarState(animated: false)
            self.regionManager.restoreState()
            self.updateTabBarLeading()
        }

        // Refresh stale-tab badges when channels cross the interaction threshold.
        elapsedTimeTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshAllTabs() }
        }
    }

    deinit {
        elapsedTimeTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    /// Set the notification service after initialization.
    func setNotificationService(_ service: NotificationService) {
        self.notificationService = service
    }

    /// Set the profile manager after services are initialized.
    func setProfileManager(_ manager: SessionProfileManager) {
        self.profileManager = manager
        refreshLauncher()
        Task { [weak self, manager] in
            _ = await manager.refreshDiscoveredSessions()
            self?.refreshLauncher()
        }
    }

    private func setupLayout() {
        buildAppContentLayoutIfNeeded()
        guard let contentView = window.contentView else { return }
        attachAppContentHost(to: contentView)
    }

    private func buildAppContentLayoutIfNeeded() {
        guard appContentHost.superview == nil,
              appContentHost.subviews.isEmpty else { return }

        appContentHost.identifier = NSUserInterfaceItemIdentifier("app-content-host")
        appContentHost.translatesAutoresizingMaskIntoConstraints = false
        appContentHost.wantsLayer = true
        appContentHost.layer?.backgroundColor = NSColor.clear.cgColor
        appContentHost.addLayoutGuide(appContentBodyGuide)

        // External chrome bands — four edge strips that surround the main
        // content. Added first so they live behind/beside the split view.
        // Default to zero size; a skin with `surfaces.top.background` etc.
        // will inflate them via the skin engine in a later task.
        for band in [topChromeBand, rightChromeBand, bottomChromeBand, leftChromeBand] {
            band.translatesAutoresizingMaskIntoConstraints = false
            band.wantsLayer = true
            appContentHost.addSubview(band)
        }

        // Configure split view (holds the three internal sections)
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.delegate = self
        splitView.translatesAutoresizingMaskIntoConstraints = false
        appContentHost.addSubview(splitView)

        // Sidebar container: launcher at top, tab list below
        sidebarContainer.translatesAutoresizingMaskIntoConstraints = false
        sidebarContainer.wantsLayer = true
        sidebarContainer.layer?.backgroundColor = NSColor.clear.cgColor
        sidebarContainer.layer?.isOpaque = false

        sessionLauncher.translatesAutoresizingMaskIntoConstraints = false
        sidebarView.translatesAutoresizingMaskIntoConstraints = false

        // Right pane: tab bar (hidden when sidebar expanded) + terminal + input
        rightPane.translatesAutoresizingMaskIntoConstraints = false
        rightPane.setAccessibilityElement(false)
        rightPane.setAccessibilityRole(.group)
        rightPaneContentHost.translatesAutoresizingMaskIntoConstraints = false
        rightPaneContentHost.setAccessibilityElement(false)
        rightPaneContentHost.setAccessibilityRole(.group)
        rightPaneVesselContainer.translatesAutoresizingMaskIntoConstraints = false
        rightPaneVesselContainer.setAccessibilityElement(false)
        rightPaneVesselContainer.setAccessibilityRole(.group)

        tabBar.translatesAutoresizingMaskIntoConstraints = false
        splitPaneManager.translatesAutoresizingMaskIntoConstraints = false
        inputResizeHandle.translatesAutoresizingMaskIntoConstraints = false
        inputContainer.translatesAutoresizingMaskIntoConstraints = false
        composerModeControl.translatesAutoresizingMaskIntoConstraints = false
        inputUnavailableView.translatesAutoresizingMaskIntoConstraints = false

        let inputUnavailableStack = NSStackView(views: [inputUnavailableLabel, inputRecoveryButton])
        inputUnavailableStack.orientation = .horizontal
        inputUnavailableStack.alignment = .centerY
        inputUnavailableStack.spacing = 12
        inputUnavailableStack.translatesAutoresizingMaskIntoConstraints = false
        inputUnavailableView.addSubview(inputUnavailableStack)
        NSLayoutConstraint.activate([
            inputUnavailableStack.centerXAnchor.constraint(equalTo: inputUnavailableView.centerXAnchor),
            inputUnavailableStack.centerYAnchor.constraint(equalTo: inputUnavailableView.centerYAnchor),
            inputUnavailableStack.leadingAnchor.constraint(greaterThanOrEqualTo: inputUnavailableView.leadingAnchor, constant: 16),
            inputUnavailableStack.trailingAnchor.constraint(lessThanOrEqualTo: inputUnavailableView.trailingAnchor, constant: -16),
        ])

        let tabBarHeight = tabBar.heightAnchor.constraint(equalToConstant: 32)
        self.tabBarHeightConstraint = tabBarHeight
        let handleHeight = inputResizeHandle.heightAnchor.constraint(equalToConstant: inputResizeHandleHeight)
        self.inputResizeHandleHeightConstraint = handleHeight
        let ihc = inputContainer.heightAnchor.constraint(equalToConstant: inputMinHeight)
        ihc.isActive = true
        inputHeightConstraint = ihc

        installStandardTabBarInAppContentHost()
        installStandardRightPaneContentLayout()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(inputTextDidChange(_:)),
            name: NSText.didChangeNotification,
            object: inputBox
        )
        channelManager.channelDidActuallyRemove = { [weak self] channel in
            (channel.contentView as? HoloscapeTerminalView)?.onAlternateScreenChanged = nil
            self?.composerStates.removeState(for: channel.channelId)
            self?.channelOutputSearchController.remove(channelID: channel.channelId)
        }

        // Add panes to split view.
        splitView.addArrangedSubview(sidebarContainer)
        splitView.addArrangedSubview(rightPane)
        applyAppContentLayout(nil)

        // External band sizing. Width/height constants default to zero so
        // the bands don't affect layout until a skin inflates them.
        let topH = topChromeBand.heightAnchor.constraint(equalToConstant: 0)
        let rightW = rightChromeBand.widthAnchor.constraint(equalToConstant: 0)
        let bottomH = bottomChromeBand.heightAnchor.constraint(equalToConstant: 0)
        let leftW = leftChromeBand.widthAnchor.constraint(equalToConstant: 0)
        topChromeBandHeight = topH
        rightChromeBandWidth = rightW
        bottomChromeBandHeight = bottomH
        leftChromeBandWidth = leftW

        NSLayoutConstraint.activate([
            // Top band pinned just below the tab bar
            topChromeBand.topAnchor.constraint(equalTo: appContentBodyGuide.topAnchor),
            topChromeBand.leadingAnchor.constraint(equalTo: appContentHost.leadingAnchor),
            topChromeBand.trailingAnchor.constraint(equalTo: appContentHost.trailingAnchor),
            topH,

            // Bottom band pinned across the window bottom
            bottomChromeBand.bottomAnchor.constraint(equalTo: appContentHost.bottomAnchor),
            bottomChromeBand.leadingAnchor.constraint(equalTo: appContentHost.leadingAnchor),
            bottomChromeBand.trailingAnchor.constraint(equalTo: appContentHost.trailingAnchor),
            bottomH,

            // Left band between the top and bottom bands, on the leading edge
            leftChromeBand.topAnchor.constraint(equalTo: topChromeBand.bottomAnchor),
            leftChromeBand.bottomAnchor.constraint(equalTo: bottomChromeBand.topAnchor),
            leftChromeBand.leadingAnchor.constraint(equalTo: appContentHost.leadingAnchor),
            leftW,

            // Right band between the top and bottom bands, on the trailing edge
            rightChromeBand.topAnchor.constraint(equalTo: topChromeBand.bottomAnchor),
            rightChromeBand.bottomAnchor.constraint(equalTo: bottomChromeBand.topAnchor),
            rightChromeBand.trailingAnchor.constraint(equalTo: appContentHost.trailingAnchor),
            rightW,

            // Split view fills the interior between all four bands
            splitView.topAnchor.constraint(equalTo: topChromeBand.bottomAnchor),
            splitView.bottomAnchor.constraint(equalTo: bottomChromeBand.topAnchor),
            splitView.leadingAnchor.constraint(equalTo: leftChromeBand.trailingAnchor),
            splitView.trailingAnchor.constraint(equalTo: rightChromeBand.leadingAnchor),
        ])

        // Set holding priorities
        splitView.setHoldingPriority(.defaultLow, forSubviewAt: 0)      // sidebar can shrink
        splitView.setHoldingPriority(.defaultHigh, forSubviewAt: 1)     // terminal keeps space
    }

    func attachAppContentHost(to container: NSView) {
        if appContentHostContainer === container, appContentHost.superview === container {
            return
        }

        NSLayoutConstraint.deactivate(appContentHostConstraints)
        appContentHostConstraints.removeAll()
        NSLayoutConstraint.deactivate(appContentBodyGuideConstraints)
        appContentBodyGuideConstraints.removeAll()
        appContentHost.removeFromSuperview()

        container.addSubview(appContentHost)
        let constraints = [
            appContentHost.topAnchor.constraint(equalTo: container.topAnchor),
            appContentHost.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            appContentHost.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            appContentHost.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ]
        NSLayoutConstraint.activate(constraints)
        appContentHostConstraints = constraints
        appContentHostContainer = container

        let bodyGuideConstraints = [
            appContentBodyGuide.leadingAnchor.constraint(equalTo: appContentHost.leadingAnchor),
            appContentBodyGuide.trailingAnchor.constraint(equalTo: appContentHost.trailingAnchor),
            appContentBodyGuide.bottomAnchor.constraint(equalTo: appContentHost.bottomAnchor),
            appContentBodyGuide.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
        ]
        NSLayoutConstraint.activate(bodyGuideConstraints)
        appContentBodyGuideConstraints = bodyGuideConstraints
        appContentBodyTopConstraint = bodyGuideConstraints.last

        if container is InteriorView {
            tabBarLeadingConstraint?.constant = 0
        } else {
            tabBarLeadingConstraint?.constant = 80
        }
        if activeIslandsDescriptor == nil {
            installStandardTabBarInAppContentHost()
        }
    }

    private func setupKeyboardShortcuts() {
        let newItem = NSMenuItem(title: "New Session", action: #selector(handleNewSession), keyEquivalent: "n")
        newItem.target = self

        let newShellChannelItem = NSMenuItem(title: "New Shell Channel", action: #selector(createShellChannel), keyEquivalent: "n")
        newShellChannelItem.keyEquivalentModifierMask = [.command, .shift]
        newShellChannelItem.target = self

        let newChannelItem = NSMenuItem(title: "New Channel", action: #selector(presentUnifiedChannelLauncher), keyEquivalent: "")
        newChannelItem.target = self

        let closeItem = NSMenuItem(title: "Close Channel", action: #selector(closeActiveChannel), keyEquivalent: "w")
        closeItem.target = self

        let pruneScrollbackItem = NSMenuItem(title: "Clear Active Channel Scrollback Tail", action: #selector(clearActiveChannelScrollbackTail), keyEquivalent: "")
        pruneScrollbackItem.target = self

        let toggleSidebarItem = NSMenuItem(title: "Toggle Sidebar", action: #selector(toggleSidebar), keyEquivalent: "s")
        toggleSidebarItem.keyEquivalentModifierMask = [.command, .shift]
        toggleSidebarItem.target = self

        if let fileMenu = NSApp.mainMenu?.item(withTitle: "File")?.submenu {
            fileMenu.addItem(newItem)
            fileMenu.addItem(newShellChannelItem)
            fileMenu.addItem(newChannelItem)
            fileMenu.addItem(closeItem)
            fileMenu.addItem(pruneScrollbackItem)
            fileMenu.addItem(NSMenuItem.separator())
            fileMenu.addItem(toggleSidebarItem)
        }

        // View menu: reader mode + four chrome region toggles.
        // Building these here (not in AppDelegate) lets us set
        // `target = self` explicitly, which is consistent with every other
        // MainWindowController-owned menu item. Responder-chain dispatch
        // would otherwise silently fail to fire under certain focused-view
        // conditions (sheets, popovers, text field focus).
        if let viewMenu = NSApp.mainMenu?.item(withTitle: "View")?.submenu {
            // Reader Mode — floating NSPanel with the active channel's
            // scrollback as plain text (ANSI stripped). ⌘⇧R rather than
            // ⌘R because ⌘R is too commonly "reload" in dev tools; the
            // shift modifier keeps the shortcut specific to Holoscape.
            let readerModeItem = NSMenuItem(
                title: "Reader Mode",
                action: #selector(toggleReaderMode),
                keyEquivalent: "r"
            )
            readerModeItem.keyEquivalentModifierMask = [.command, .shift]
            readerModeItem.target = self
            viewMenu.addItem(readerModeItem)

            viewMenu.addItem(makeFindMenuItem())

            viewMenu.addItem(NSMenuItem.separator())

            // External chrome region toggles. All four bands exist as
            // dedicated NSViews; their expanded size is zero until a skin
            // paints them. The toggle is a real state change — the user's
            // preference is persisted so when a skin loads, the skin engine
            // honors it (inflate if expanded, keep 0 if collapsed).
            let toggleTopItem = NSMenuItem(title: "Toggle Top Chrome", action: #selector(toggleTopChrome), keyEquivalent: "")
            toggleTopItem.target = self
            viewMenu.addItem(toggleTopItem)

            let toggleRightItem = NSMenuItem(title: "Toggle Right Chrome", action: #selector(toggleRightChrome), keyEquivalent: "")
            toggleRightItem.target = self
            viewMenu.addItem(toggleRightItem)

            let toggleBottomItem = NSMenuItem(title: "Toggle Bottom Chrome", action: #selector(toggleBottomChrome), keyEquivalent: "")
            toggleBottomItem.target = self
            viewMenu.addItem(toggleBottomItem)

            let toggleLeftItem = NSMenuItem(title: "Toggle Left Chrome", action: #selector(toggleLeftChrome), keyEquivalent: "")
            toggleLeftItem.target = self
            viewMenu.addItem(toggleLeftItem)

            viewMenu.addItem(NSMenuItem.separator())

            // Density mode picker — a submenu with three mutually-exclusive
            // items that show a checkmark on the active mode. Living in the
            // menu bar (not a settings window) so it's one click away, the
            // same way Settings itself is reachable.
            let densityMenuItem = NSMenuItem(title: "Density", action: nil, keyEquivalent: "")
            let densityMenu = NSMenu(title: "Density")

            let fullItem = NSMenuItem(title: "Full", action: #selector(setDensityFull), keyEquivalent: "")
            fullItem.target = self
            densityMenu.addItem(fullItem)
            densityFullMenuItem = fullItem

            let minimalItem = NSMenuItem(title: "Minimal", action: #selector(setDensityMinimal), keyEquivalent: "")
            minimalItem.target = self
            densityMenu.addItem(minimalItem)
            densityMinimalMenuItem = minimalItem

            let offItem = NSMenuItem(title: "Off", action: #selector(setDensityOff), keyEquivalent: "")
            offItem.target = self
            densityMenu.addItem(offItem)
            densityOffMenuItem = offItem

            densityMenuItem.submenu = densityMenu
            viewMenu.addItem(densityMenuItem)

            updateDensityMenuChecks(for: densityModeManager.mode)
        }

        // Cmd+1-9 channel switching via local event monitor
        setupChannelSwitchShortcuts()
    }

    nonisolated(unsafe) private var keyMonitor: Any?

    private func setupChannelSwitchShortcuts() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel]) { [weak self] event in
            if event.window === self?.window {
                self?.recordActiveChannelInteraction()
            }
            guard event.type == .keyDown else { return event }
            guard let self else { return event }
            guard self.shouldRouteSearchShortcut(eventWindow: event.window, keyCode: event.keyCode) else {
                return event
            }

            let searchKey: String
            switch event.keyCode {
            case 3: searchKey = "f"
            case 5: searchKey = "g"
            case 36, 76: searchKey = "return"
            case 53: searchKey = "escape"
            default: searchKey = event.charactersIgnoringModifiers ?? ""
            }
            switch self.channelOutputSearchController.handleKey(
                key: searchKey,
                modifiers: event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            ) {
            case .open:
                self.presentSearch()
                return nil
            case .next:
                self.searchBarDidRequestNext(self.searchBar)
                return nil
            case .previous:
                self.searchBarDidRequestPrevious(self.searchBar)
                return nil
            case .close:
                self.searchBarDidClose(self.searchBar)
                return nil
            case .ignored:
                break
            }

            guard event.modifierFlags.contains(.command) else { return event }
            let hasShift = event.modifierFlags.contains(.shift)

            // Cmd+D → split horizontal, Cmd+Shift+D → split vertical
            if event.keyCode == 2 {  // 'd'
                if hasShift {
                    self.splitPaneManager.splitVertical()
                } else {
                    self.splitPaneManager.splitHorizontal()
                }
                return nil
            }

            // Cmd+Shift+W → close split pane (only when multiple panes)
            if event.keyCode == 13 && hasShift {
                if self.splitPaneManager.paneCount > 1 {
                    self.splitPaneManager.closeActivePane()
                }
                return nil  // consume even with 1 pane to prevent system handling
            }

            // Key codes 18-26 map to digits 1-9
            let digitKeyCodes: [UInt16: Int] = [
                18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9,
            ]
            guard let position = digitKeyCodes[event.keyCode] else { return event }
            let channels = self.channelsInTabOrder()
            if position <= channels.count {
                self.switchToChannel(channels[position - 1].channelId)
                return nil
            }
            return event
        }
    }

    private func recordActiveChannelInteraction() {
        guard let activeChannelId,
              let channel = channelManager.channel(for: activeChannelId) else { return }
        channel.recordUserInteraction(at: Date())
    }

    /// View menu "Reader Mode" action (⌘⇧R). Toggles the floating
    /// reader panel for the active channel. Silently no-ops when no
    /// channel is active — the menu item stays available but a toggle
    /// with no channel just logs and returns.
    ///
    /// Passes the shared `animationEngine` so Reader Mode can
    /// suppress in-flight chrome animations on entry (card #6027
    /// closed the wiring gap — this used to be `nil`).
    @objc func toggleReaderMode() {
        if readerModeController.isActive {
            readerModeController.dismiss()
            return
        }
        guard let id = activeChannelId,
              let channel = channelManager.channel(for: id) else {
            NSLog("MainWindowController: Reader Mode invoked with no active channel — ignoring")
            return
        }
        // Amplify Task 17.1 — inject the current skin context so
        // Reader Mode can theme its panel surfaces. Reassigned each
        // activation so skin switches mid-session pick up the change
        // on the next Reader Mode open (no need to toggle twice).
        readerModeController.skinContext = skinContext
        readerModeController.activate(
            for: channel,
            parentWindow: window,
            animationEngine: animationEngine
        )
    }

    private func makeFindMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Find", action: #selector(toggleSearch), keyEquivalent: "")
        item.target = self
        return item
    }

    @objc func toggleSearch() {
        if channelOutputSearchController.isPresented {
            searchBarDidClose(searchBar)
        } else {
            presentSearch()
        }
    }

    func presentSearch() {
        channelOutputSearchController.present()
        searchBar.isHidden = false
        searchBarHeightConstraint?.constant = 34
        searchBar.setQuery(channelOutputSearchController.activeQuery)
        refreshSearchBar()
        searchBar.focus()
    }

    private func refreshSearchBar() {
        guard let model = channelOutputSearchController.activeModel else {
            searchBar.updateMatchInfo(total: 0, current: 0)
            return
        }
        searchBar.updateMatchInfo(
            total: model.matches.count,
            current: model.currentIndex.map { $0 + 1 } ?? 0
        )
    }

    private func registerSearchSource(for channel: any ChannelController) {
        if let terminal = channel.contentView as? HoloscapeTerminalView {
            channelOutputSearchController.register(channelID: channel.channelId, source: .terminal(terminal))
            return
        }
        if let textView = textView(in: channel.contentView) {
            channelOutputSearchController.register(channelID: channel.channelId, source: .textView(textView))
        }
    }

    private func textView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView { return textView }
        for child in view.subviews {
            if let textView = textView(in: child) { return textView }
        }
        return nil
    }

    func searchBar(_ searchBar: SearchBarView, didChangeQuery query: String) {
        _ = channelOutputSearchController.updateQuery(query)
        refreshSearchBar()
    }

    func searchBarDidRequestNext(_ searchBar: SearchBarView) {
        _ = channelOutputSearchController.next()
        refreshSearchBar()
    }

    func searchBarDidRequestPrevious(_ searchBar: SearchBarView) {
        _ = channelOutputSearchController.previous()
        refreshSearchBar()
    }

    func searchBarDidClose(_ searchBar: SearchBarView) {
        channelOutputSearchController.close()
        searchBar.isHidden = true
        searchBarHeightConstraint?.constant = 0
        searchBar.clear()
        if let activeChannelId,
           let channel = channelManager.channel(for: activeChannelId) {
            focusInput(for: channel)
        } else {
            window.makeFirstResponder(inputBox)
        }
    }


    // Skin, surface, shape, vessel, and island layout methods live in
    // MainWindowController+SkinLayout.swift.

    // MARK: - External chrome bands (ChromeRegionManagerDelegate)

    /// Toggles one of the four external decorative chrome bands by
    /// modulating its size constraint. When expanded, the band shows at
    /// `externalBandDefaultExpandedSize` (zero today — the skin engine
    /// will inflate bands at skin-apply time in a later task). When
    /// collapsed, the size goes to zero unconditionally.
    func regionManager(
        _ manager: ChromeRegionManager,
        setRegion region: ChromeRegionManager.Region,
        collapsed: Bool,
        animated: Bool
    ) {
        let target: CGFloat = collapsed ? 0 : externalBandDefaultExpandedSize
        // setupLayout assigns all four constraints unconditionally; a nil
        // here means the delegate fired before layout ran, which is a
        // programming error we want to surface, not swallow.
        let constraint: NSLayoutConstraint
        switch region {
        case .top:
            guard let c = topChromeBandHeight else { preconditionFailure("topChromeBandHeight not set — delegate fired before setupLayout") }
            constraint = c
        case .right:
            guard let c = rightChromeBandWidth else { preconditionFailure("rightChromeBandWidth not set — delegate fired before setupLayout") }
            constraint = c
        case .bottom:
            guard let c = bottomChromeBandHeight else { preconditionFailure("bottomChromeBandHeight not set — delegate fired before setupLayout") }
            constraint = c
        case .left:
            guard let c = leftChromeBandWidth else { preconditionFailure("leftChromeBandWidth not set — delegate fired before setupLayout") }
            constraint = c
        }

        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                constraint.animator().constant = target
            }
        } else {
            constraint.constant = target
        }
    }

    @objc func toggleTopChrome() {
        regionManager.toggleRegion(.top)
    }

    @objc func toggleRightChrome() {
        regionManager.toggleRegion(.right)
    }

    @objc func toggleBottomChrome() {
        regionManager.toggleRegion(.bottom)
    }

    @objc func toggleLeftChrome() {
        regionManager.toggleRegion(.left)
    }

    // MARK: - Density mode menu

    @objc func setDensityFull() {
        densityModeManager.setMode(.full)
    }

    @objc func setDensityMinimal() {
        densityModeManager.setMode(.minimal)
    }

    @objc func setDensityOff() {
        densityModeManager.setMode(.off)
    }

    @objc private func densityModeDidChange(_ notification: Notification) {
        guard
            let rawValue = notification.userInfo?["current"] as? String,
            let mode = DensityModeManager.Mode(rawValue: rawValue)
        else {
            // Malformed notification — log so the desync between menu
            // checkmarks and actual mode is visible rather than silent.
            NSLog("MainWindowController: .densityModeDidChange received with malformed userInfo: \(String(describing: notification.userInfo))")
            return
        }
        updateDensityMenuChecks(for: mode)
        updateDensityModeOnChrome(mode)
    }

    @objc private func accessibilityDisplayOptionsDidChange(_ notification: Notification) {
        handleReduceMotionChange()
    }

    private func updateDensityMenuChecks(for mode: DensityModeManager.Mode) {
        densityFullMenuItem?.state = (mode == .full) ? .on : .off
        densityMinimalMenuItem?.state = (mode == .minimal) ? .on : .off
        densityOffMenuItem?.state = (mode == .off) ? .on : .off
    }

    // MARK: - NSWindowDelegate

    func windowDidMove(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        guard !isReconstructingWindow else { return }
        reconcileFullScreenStateAfterWindowReconstruction()
        guard !isWindowEffectivelyFullScreen else { return }
        lastNormalWindowFrame = window.frame
        scheduleWindowFrameSave(for: window.frame)
    }

    func windowDidResize(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        guard !isReconstructingWindow else { return }
        reconcileFullScreenStateAfterWindowReconstruction()
        guard !isWindowEffectivelyFullScreen else { return }
        lastNormalWindowFrame = window.frame
        scheduleWindowFrameSave(for: window.frame)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let id = activeChannelId,
              let channel = channelManager.channel(for: id) else { return }
        focusInput(for: channel)
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        windowFrameSaveWorkItem?.cancel()
        windowFrameSaveWorkItem = nil
        isWindowInFullScreen = true
        reconstructedWindowDroppedFullScreenStyle = false
        lastNormalWindowFrame = window.frame
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        updateChromeZoomButtonLabel(isFullScreen: true)
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        isWindowInFullScreen = false
        reconstructedWindowDroppedFullScreenStyle = false
        lastNormalWindowFrame = window.frame
        scheduleWindowFrameSave(for: window.frame)
        updateChromeZoomButtonLabel(isFullScreen: false)
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        windowFrameSaveWorkItem?.cancel()
        windowFrameSaveWorkItem = nil
        _ = saveWindowFrame()
        elapsedTimeTimer?.invalidate()
        elapsedTimeTimer = nil
        pendingReloadWorkItem?.cancel()
        pendingReloadWorkItem = nil
        saveStateWorkItem?.cancel()
        saveStateWorkItem = nil
        acceptedChromeAnimations.removeAll()
        chromeAnimationClock.stop()
        skinEngine.stopWatching()
        skinEngine.unregisterFonts(currentFontBundle)
        currentFontBundle = SkinFontBundle(fonts: [:], registeredURLs: [])
    }

    // MARK: - NSSplitViewDelegate

    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool {
        // The explicit sidebar toggle owns collapse. Divider dragging must
        // preserve readable channel rows instead of snapping the pane to zero.
        return false
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        guard sidebarExpanded else { return 0 }
        return min(
            Self.minimumSidebarContentWidth,
            max(0, splitView.bounds.width - splitView.dividerThickness - Self.minimumMainContentWidth)
        )
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        // Keep the existing sidebar cap without allowing it to consume the
        // terminal/composer. Constraining the divider instead of adding a
        // required width constraint prevents AppKit from growing the window
        // off-screen to satisfy Auto Layout while the user drags.
        return min(
            350,
            max(0, splitView.bounds.width - splitView.dividerThickness - Self.minimumMainContentWidth)
        )
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard sidebarExpanded,
              splitView.subviews.count == 2 else { return }

        let currentPosition = splitView.subviews[0].frame.width
        let minimumPosition = self.splitView(
            splitView,
            constrainMinCoordinate: currentPosition,
            ofSubviewAt: 0
        )
        let maximumPosition = self.splitView(
            splitView,
            constrainMaxCoordinate: currentPosition,
            ofSubviewAt: 0
        )
        let clampedPosition = min(max(currentPosition, minimumPosition), maximumPosition)
        guard abs(clampedPosition - currentPosition) > 0.5 else { return }
        splitView.setPosition(clampedPosition, ofDividerAt: 0)
    }

    func splitView(_ splitView: NSSplitView, shouldCollapseSubview subview: NSView, forDoubleClickOnDividerAt dividerIndex: Int) -> Bool {
        return false
    }

    // MARK: - URL Scheme

    enum ChannelOpenResult: Equatable {
        case created(UUID)
        case mutationsDisabled
        case unsupportedType(String)
    }

    @discardableResult
    func openChannel(type: String, directory: String?, label: String?, command: String? = nil) -> ChannelOpenResult {
        guard channelMutationEnabled else { return .mutationsDisabled }
        let explicitDir = directory.flatMap { path -> URL? in
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return DefaultWorkingDirectory.expandedURL(from: trimmed)
        }

        switch type {
        case "shell":
            let dir = explicitDir
            let dirName = dir?.lastPathComponent
            let effectiveLabel = label ?? dirName
            let channel = channelManager.createChannel(
                type: .shell,
                role: effectiveLabel ?? "Shell",
                workingDirectory: dir
            ) { id, _, _, instanceNum, workDir in
                ShellChannelController.brokerBacked(
                    id: id,
                    instanceNumber: instanceNum,
                    label: effectiveLabel,
                    workingDirectory: workDir?.path,
                    coordinator: self.channelManager.brokerBackedTerminalCoordinator
                )
            }
            Self.applyUserSuppliedDisplayLabel(label, to: channel)
            channel.delegate = self
            configureChannelPresentation(channel)
            channel.activate()
            if let cmd = command {
                // Small delay to let shell initialize before sending command
                let channelRef = channel
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    // Append a newline if missing so the command actually executes
                    // rather than being typed-but-not-submitted (affects URL scheme
                    // cmd= parameter and any other caller passing a raw command).
                    channelRef.sendInput(cmd.hasSuffix("\n") ? cmd : cmd + "\n")
                }
            }
            switchToChannel(channel.channelId)
            return .created(channel.channelId)

        case "agent":
            let dir = DefaultWorkingDirectory.launchURL(fromOptionalPath: directory)
            let channel = channelManager.createChannel(
                type: .agentDirect,
                role: label,
                workingDirectory: dir
            ) { id, _, _, instanceNum, workDir in
                AgentChannelController.brokerBacked(
                    id: id,
                    authType: .oauth,
                    workingDirectory: workDir,
                    userLabel: label,
                    instanceNumber: instanceNum,
                    useRawLabel: true,
                    command: command ?? "claude",
                    coordinator: self.channelManager.brokerBackedTerminalCoordinator
                )
            }
            Self.applyUserSuppliedDisplayLabel(label, to: channel)
            channel.delegate = self
            configureChannelPresentation(channel)
            channel.activate()
            switchToChannel(channel.channelId)
            return .created(channel.channelId)

        default:
            NSLog("Holoscape openChannel: unknown type '\(type)'")
            return .unsupportedType(type)
        }
    }

    /// Treat an explicit user label as presentation, while leaving launch identity
    /// and instance numbering available for persistence and process ownership.
    static func applyUserSuppliedDisplayLabel(
        _ label: String?,
        to channel: any ChannelController
    ) {
        guard let normalized = ChannelCustomDisplayLabel.normalized(label) else { return }
        channel.setCustomDisplayLabel(normalized)
    }

    // MARK: - Channel Operations

    let ptyChannelTypes: Set<ChannelType> = [.shell, .agentDirect, .agentAPI, .ssh]

    func switchToChannel(_ id: UUID) {
        guard id != activeChannelId else { return }
        activateChannel(id, updateSplitPane: true)
    }

    private func refreshActiveChannelContent() {
        guard let id = activeChannelId,
              let channel = channelManager.channel(for: id) else { return }
        splitPaneManager.showContent(channel.contentView, channelId: id, compiledShader: cachedShader)
    }

    private func activateChannel(_ id: UUID, updateSplitPane: Bool) {
        guard let channel = channelManager.channel(for: id) else { return }
        let previousLabel = activeChannelId.flatMap { channelManager.channel(for: $0)?.displayLabel }
        if let previousId = activeChannelId {
            composerStates.updateDraft(inputBox.draftForChannelSwitch, for: previousId)
            let previousChannel = channelManager.channel(for: previousId)
            previousChannel?.commandHistory.reset()
            (previousChannel?.contentView as? HoloscapeTerminalView)?.onAlternateScreenChanged = nil
        }
        activeChannelId = id
        registerSearchSource(for: channel)
        channelOutputSearchController.activate(channelID: id)
        channel.recordUserInteraction(at: Date())
        channel.hasUnread = false
        apiServer?.clearNotification(for: id)
        publishActiveChannelStateToReactiveSnapshot(channel)
        if updateSplitPane {
            splitPaneManager.showContent(channel.contentView, channelId: id, compiledShader: cachedShader)
        }
        refreshAllTabs()
        historyBuffer.recordChannelSwitch(from: previousLabel, to: channel.displayLabel)

        let state = composerStates.state(for: id)
        inputBox.replaceComposerText(state.draft)
        inputBox.exitHistoryNavigation()
        inputBox.setPlaceholderChannelName(channel.displayLabel)
        if channelOutputSearchController.isPresented {
            searchBar.setQuery(channelOutputSearchController.activeQuery)
            refreshSearchBar()
        }
        bindAlternateScreenObservation(for: channel)
        applyComposerPresentation(for: channel)
        scheduleSaveState()
    }

    /// Store `appearance` and propagate it to every open channel.
    func applyAppearance(_ appearance: AppearanceConfig) {
        currentAppearance = appearance
        for channel in channelManager.allChannels() {
            channel.applyAppearance(appearance)
        }
    }

    /// Apply both the active `skinContext` and `currentAppearance` to `channel`.
    func configureChannelPresentation(_ channel: any ChannelController) {
        channel.applyPresentation(skinContext: skinContext, appearance: currentAppearance)
    }

    func applySkinContext(to channel: any ChannelController) {
        channel.applySkinContext(skinContext)
    }

    /// Schedule a tab refresh for the end of the current run loop cycle.
    /// Multiple calls within the same cycle are coalesced into one.
    func scheduleRefreshAllTabs() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            self.refreshAllTabsNow()
        }
    }

    /// Debounce saveState() — waits 1s after the last call before writing to disk.
    private func scheduleSaveState() {
        // Skip state persistence during UI testing to prevent cross-test pollution
        if CommandLine.arguments.contains("--ui-testing") &&
           !CommandLine.arguments.contains("--restore-channels") {
            return
        }
        saveStateWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.saveChannelState()
        }
        saveStateWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: item)
    }

    @discardableResult
    func saveWindowFrame() -> Bool {
        saveWindowFrame(capturedNormalFrame: nil)
    }

    @discardableResult
    private func saveWindowFrame(capturedNormalFrame: NSRect?) -> Bool {
        var config = configService.load()
        let isFullScreen = isWindowEffectivelyFullScreen
        let capturedOrCurrentFrame = capturedNormalFrame ?? window.frame
        let frame = Self.windowFrameForPersistence(
            isFullScreen: isFullScreen,
            currentFrame: capturedOrCurrentFrame,
            lastNormalFrame: capturedNormalFrame ?? lastNormalWindowFrame,
            fallback: config.windowFrame
        )
        if !isFullScreen {
            lastNormalWindowFrame = frame
        }
        config.windowFrame = PersistedWindowFrame(rect: frame)
        return configService.save(config)
    }

    static func windowFrameForPersistence(
        isFullScreen: Bool,
        currentFrame: NSRect,
        lastNormalFrame: NSRect,
        fallback: PersistedWindowFrame?
    ) -> NSRect {
        guard isFullScreen else { return currentFrame }
        return lastNormalFrame == .zero ? fallback?.cgRect ?? currentFrame : lastNormalFrame
    }

    private var isWindowEffectivelyFullScreen: Bool {
        isWindowInFullScreen || window.styleMask.contains(.fullScreen)
    }

    private func reconcileFullScreenStateAfterWindowReconstruction() {
        guard reconstructedWindowDroppedFullScreenStyle,
              isWindowInFullScreen,
              !window.styleMask.contains(.fullScreen) else { return }
        reconstructedWindowDroppedFullScreenStyle = false
        isWindowInFullScreen = false
        updateChromeZoomButtonLabel(isFullScreen: false)
    }

    private func scheduleWindowFrameSave(for frame: NSRect) {
        windowFrameSaveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.windowFrameSaveWorkItem = nil
            _ = self.saveWindowFrame(capturedNormalFrame: frame)
        }
        windowFrameSaveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: item)
    }

    @discardableResult
    func saveChannelState() -> Bool {
        channelManager.saveState(splitLayout: splitPaneManager.exportLayout())
    }

    @discardableResult
    func restoreSplitLayout() -> Bool {
        guard let layout = configService.load().splitLayout else { return false }
        let didRestore = splitPaneManager.restoreLayout(
            layout,
            compiledShader: cachedShader
        ) { [channelManager] channelID in
            channelManager.channel(for: channelID)?.contentView
        }
        guard didRestore, let activeChannelID = splitPaneManager.activeChannelId else { return false }
        switchToChannel(activeChannelID)
        return true
    }

    /// Immediately refresh all tabs (use sparingly — prefer scheduleRefreshAllTabs).
    func refreshAllTabs() {
        refreshAllTabsNow()
    }

    /// Pinning changes visible positions, not the registry's creation order.
    private func channelsInTabOrder() -> [any ChannelController] {
        let channels = channelManager.allChannels()
        let pinnedIds = channelManager.pinnedChannelIds
        guard !pinnedIds.isEmpty else { return channels }
        let timestamps = channelManager.pinnedTimestamps
        let pinned = channels.filter { pinnedIds.contains($0.channelId) }
            .sorted { (timestamps[$0.channelId] ?? .distantPast) < (timestamps[$1.channelId] ?? .distantPast) }
        return pinned + channels.filter { !pinnedIds.contains($0.channelId) }
    }

    func refreshAllTabsNow() {
        let sorted = channelsInTabOrder()
        let resolvedLabels = ChannelDisplayLabelResolver.labels(for: sorted)
        let notifications = apiServer?.channelNotifications ?? [:]
        let staleThreshold = (configService.load().tabStaleThresholdMinutes ?? 45) * 60
        let now = Date()
        tabBar.updateTabs(
            channels: sorted,
            activeId: activeChannelId,
            pinnedIds: channelManager.pinnedChannelIds,
            notifications: notifications,
            now: now,
            staleThreshold: staleThreshold,
            resolvedLabels: resolvedLabels
        )
        sidebarView.updateTabs(
            channels: sorted,
            activeId: activeChannelId,
            pinnedIds: channelManager.pinnedChannelIds,
            notifications: notifications,
            now: now,
            staleThreshold: staleThreshold,
            resolvedLabels: resolvedLabels
        )
    }

    /// Publish the focused channel's durable state into the shared skin/shader
    /// snapshot. Per-row sidebar entries keep private snapshots; this shared
    /// snapshot drives active/global chrome surfaces such as the tab bar,
    /// input panel, vessel chrome, and future shader uniforms.
    private func publishActiveChannelStateToReactiveSnapshot(_ channel: any ChannelController) {
        reactiveSnapshot.applyChannelRenderSnapshot(
            ChannelRenderSnapshot(channel: channel, isActive: true)
        )
    }

    func refreshLauncher() {
        let root = launcherRootURL()
        if let profileManager {
            let sessions = profileManager.allSessions()
            sessionLauncher.updateItems(
                configured: sessions.configured,
                builtIn: sessions.builtIn,
                discovered: sessions.discovered,
                recent: sessions.recent,
                root: root
            )
            return
        }

        if CommandLine.arguments.contains("--ui-testing") {
            sessionLauncher.updateItems(
                configured: [],
                builtIn: SessionProfileManager.builtInProfiles,
                discovered: [],
                recent: [],
                root: root
            )
        }
    }

    private func launcherRootURL() -> URL {
        if CommandLine.arguments.contains("--ui-testing"),
           let path = ProcessInfo.processInfo.environment["HOLOSCAPE_UI_TEST_LAUNCHER_ROOT"],
           !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        }
        let activeDirectory = activeChannelId.flatMap {
            channelManager.channel(for: $0)?.persistedWorkingDirectory
        }
        return DirectoryLauncherModel.root(activeDirectory: activeDirectory)
    }

    @objc func handleNewSession() {
        guard channelMutationEnabled else { return }
        presentUnifiedChannelLauncher()
    }

    @objc func presentUnifiedChannelLauncher() {
        guard channelMutationEnabled else { return }
        if !sidebarExpanded {
            sidebarExpanded = true
            applySidebarState(animated: true)

            var config = configService.load()
            config.sidebarExpanded = sidebarExpanded
            configService.save(config)
        }

        refreshLauncher()
        sessionLauncher.presentChoices()
    }

    @objc func showChannelPicker() {
        presentUnifiedChannelLauncher()
    }

    @objc func createShellChannel() {
        createShellChannelInDirectory(DefaultWorkingDirectory.preferredURL)
    }

    private func createShellChannelInDirectory(_ workingDirectory: URL) {
        guard channelMutationEnabled else { return }
        let channel = channelManager.createChannel(
            type: .shell,
            role: nil,
            workingDirectory: workingDirectory
        ) { id, _, _, instanceNum, workDir in
            return ShellChannelController.brokerBacked(
                id: id,
                instanceNumber: instanceNum,
                workingDirectory: workDir?.path,
                coordinator: self.channelManager.brokerBackedTerminalCoordinator
            )
        }
        channel.delegate = self
        configureChannelPresentation(channel)
        channel.activate()
        switchToChannel(channel.channelId)
    }

    @objc func clearActiveChannelScrollbackTail() {
        guard let activeChannelId,
              let channel = channelManager.channel(for: activeChannelId) else {
            presentScrollbackMaintenanceResult(
                title: "No Active Channel",
                message: "Select a broker-backed shell or agent channel before clearing persisted scrollback."
            )
            return
        }
        guard let brokerSessionID = channel.persistedBrokerSessionID else {
            presentScrollbackMaintenanceResult(
                title: "No Persisted Scrollback Tail",
                message: "The active channel is not backed by a persisted broker session."
            )
            return
        }

        let store = DiskBackedScrollbackStore(directory: ScrollbackPersistencePolicy.defaultDiskDirectory)
        do {
            try store.remove(for: brokerSessionID)
            presentScrollbackMaintenanceResult(
                title: "Scrollback Tail Cleared",
                message: "Cleared persisted disk scrollback for \(channel.displayLabel). The live terminal contents remain visible until overwritten or the tab is relaunched."
            )
        } catch {
            presentScrollbackMaintenanceResult(
                title: "Could Not Confirm Scrollback Clear",
                message: ScrollbackMaintenanceFormatting.clearFailure(error: String(describing: error))
            )
            NSLog("MainWindowController: failed to clear scrollback tail for \(brokerSessionID.rawValue): \(error)")
        }
    }

    private func presentScrollbackMaintenanceResult(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window)
    }

    static func resolvedAgentChannelPrompt(
        directoryInput: String,
        labelInput: String,
        defaultDirectory: URL
    ) -> (workingDirectory: URL, label: String) {
        let trimmedDirectory = directoryInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let directoryPath = trimmedDirectory.isEmpty ? defaultDirectory.path : (trimmedDirectory as NSString).expandingTildeInPath
        let workingDirectory = URL(fileURLWithPath: directoryPath)
        let trimmedLabel = labelInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultLabel = workingDirectory.lastPathComponent.isEmpty ? "Agent" : workingDirectory.lastPathComponent
        return (workingDirectory, trimmedLabel.isEmpty ? defaultLabel : trimmedLabel)
    }

    static func agentChannelPromptResult(fromInlineInput input: String, kindLabel: String, defaultDirectory: URL) -> AgentChannelPromptResult? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let normalizedKind = kindLabel.lowercased()
        guard lower == normalizedKind || lower.hasPrefix(normalizedKind + " ") else { return nil }

        let remainder = String(trimmed.dropFirst(kindLabel.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = remainder.components(separatedBy: " as ")
        let directoryInput = parts.first ?? ""
        let labelInput = parts.dropFirst().joined(separator: " as ")
        let resolved = Self.resolvedAgentChannelPrompt(
            directoryInput: directoryInput,
            labelInput: labelInput,
            defaultDirectory: defaultDirectory
        )
        return AgentChannelPromptResult(workingDirectory: resolved.workingDirectory, label: resolved.label)
    }

    private func defaultAgentChannelPrompt() -> AgentChannelPromptResult {
        let directory = DefaultWorkingDirectory.preferredURL
        let label = directory.lastPathComponent.isEmpty ? "Agent" : directory.lastPathComponent
        return AgentChannelPromptResult(workingDirectory: directory, label: label)
    }

    private func createAgentAPIKeyChannel(prompt: AgentChannelPromptResult) {
        guard channelMutationEnabled else { return }
        do {
            try createAgentChannel(authType: AgentAPIKeyResolver().authType(), prompt: prompt)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Agent API Key Not Configured"
            alert.informativeText = "Holoscape did not start an API-key agent because no Anthropic API key is stored in Keychain service ‘\(AgentAPIKeyStore.defaultService)’ account ‘\(AgentAPIKeyStore.defaultAccount)’. OAuth agent channels still work."
            alert.alertStyle = .warning
            alert.runModal()
        }
    }

    private func createAgentChannel(authType: AgentAuthType, prompt: AgentChannelPromptResult) {
        guard channelMutationEnabled else { return }
        let channel = channelManager.createChannel(
            type: { switch authType { case .oauth: return ChannelType.agentDirect; case .apiKey, .deferredAPIKey: return ChannelType.agentAPI } }(),
            role: prompt.label,
            workingDirectory: prompt.workingDirectory
        ) { id, type, _, instanceNum, workDir in
            AgentChannelController.brokerBacked(
                id: id,
                authType: authType,
                workingDirectory: workDir,
                userLabel: prompt.label,
                instanceNumber: instanceNum,
                useRawLabel: true,
                command: "claude",
                coordinator: self.channelManager.brokerBackedTerminalCoordinator
            )
        }
        channel.delegate = self
        configureChannelPresentation(channel)
        channel.activate()
        switchToChannel(channel.channelId)
    }

    private func createGroupChatChannel() {
        guard channelMutationEnabled else { return }
        guard let credentials = GroupChatEnvironmentConfig.loadValidatedCredentials() else {
            let alert = NSAlert()
            alert.messageText = "Chat Not Configured"
            alert.informativeText = "~/.claude/agent-chat.env is missing a valid HTTP(S) AGENT_CHAT_URL or AGENT_CHAT_API_KEY"
            alert.runModal()
            return
        }

        let channel = channelManager.createChannel(
            type: .groupChat,
            role: "Chat",
            workingDirectory: nil
        ) { id, _, role, instanceNum, _ in
            Self.builtInGroupChatController(
                id: id,
                apiURL: credentials.apiURL,
                apiKey: credentials.apiKey,
                label: role,
                instanceNumber: instanceNum
            )
        }
        channel.delegate = self
        configureChannelPresentation(channel)
        channel.activate()
        switchToChannel(channel.channelId)
    }

    static func builtInGroupChatController(
        id: UUID,
        apiURL: URL,
        apiKey: String,
        label: String,
        instanceNumber: Int?
    ) -> GroupChatChannelController {
        GroupChatChannelController(
            id: id,
            apiURL: apiURL.absoluteString,
            apiKey: apiKey,
            label: label,
            instanceNumber: instanceNumber
        )
    }

    private func createBridgeChannel() {
        guard channelMutationEnabled else { return }
        let cm = channelManager
        let channel = channelManager.createChannel(
            type: .bridge,
            role: "Bridge",
            workingDirectory: nil
        ) { id, _, _, instanceNum, _ in
            BridgeChannelController(id: id, channelManager: cm, instanceNumber: instanceNum)
        }
        channel.delegate = self
        configureChannelPresentation(channel)
        channel.activate()
        switchToChannel(channel.channelId)
    }

    internal func launchSession(from profile: SessionProfile) {
        guard channelMutationEnabled else { return }
        let resolved = profile.resolved(with: configService.load().sshDefaults)
        do {
            let channel = try channelManager.createChannel(from: resolved)
            channel.delegate = self
            configureChannelPresentation(channel)
            channel.activate()
            profileManager?.recordRecentSession(profile: resolved)
            refreshLauncher()
            switchToChannel(channel.channelId)
        } catch {
            sessionLaunchErrorPresenter(error, window)
        }
    }

    @objc func closeActiveChannel() {
        guard let id = activeChannelId,
              let channel = channelManager.channel(for: id) else { return }

        // Show confirmation for active channels
        if channel.state == .active {
            let alert = NSAlert()
            alert.messageText = "Close Channel"
            alert.informativeText = "The channel \"\(channel.displayLabel)\" is still active. Are you sure you want to close it?"
            alert.addButton(withTitle: "Close")
            alert.addButton(withTitle: "Cancel")
            alert.alertStyle = .warning

            if alert.runModal() != .alertFirstButtonReturn {
                return
            }
        }

        closeChannel(id: id)
    }

    func closeChannel(
        id: UUID,
        completion: @escaping @MainActor (TerminalCleanupOutcome) -> Void = { _ in }
    ) {
        guard channelMutationEnabled else {
            completion(.retryableFailure(TerminalSessionFailure(
                kind: .failed,
                description: "Channel close is temporarily unavailable"
            )))
            return
        }
        (channelManager.channel(for: id)?.contentView as? HoloscapeTerminalView)?.onAlternateScreenChanged = nil
        channelManager.closeChannel(id: id, completion: completion)

        splitPaneManager.removeChannel(channelId: id)
        if activeChannelId == id {
            activeChannelId = nil
            if let first = channelManager.allChannels().first {
                switchToChannel(first.channelId)
                // switchToChannel already called refreshAllTabs + scheduleSaveState
                return
            }
            // Last channel was closed — create a fresh shell so the window isn't empty
            let defaultDir = DefaultWorkingDirectory.preferredURL
            let channel = channelManager.createChannel(
                type: .shell,
                role: nil,
                workingDirectory: defaultDir
            ) { id, _, _, instanceNum, workDir in
                ShellChannelController.brokerBacked(
                    id: id,
                    instanceNumber: instanceNum,
                    workingDirectory: workDir?.path
                )
            }
            channel.delegate = self
            configureChannelPresentation(channel)
            channel.activate()
            switchToChannel(channel.channelId)
            return
        }
        refreshAllTabs()
        scheduleSaveState()
    }

    // MARK: - Context Menu

    func buildContextMenu(for channelId: UUID) -> NSMenu? {
        guard let channel = channelManager.channel(for: channelId) else { return nil }

        let menu = NSMenu()
        menu.autoenablesItems = false

        let closeItem = NSMenuItem(title: "Close", action: #selector(contextMenuClose(_:)), keyEquivalent: "")
        closeItem.target = self
        closeItem.representedObject = channelId
        closeItem.isEnabled = channelMutationEnabled
        menu.addItem(closeItem)

        let renameItem = NSMenuItem(title: "Rename", action: #selector(contextMenuRename(_:)), keyEquivalent: "")
        renameItem.target = self
        renameItem.representedObject = channelId
        renameItem.isEnabled = channelMutationEnabled
        menu.addItem(renameItem)

        let duplicateItem = NSMenuItem(title: "Duplicate", action: #selector(contextMenuDuplicate(_:)), keyEquivalent: "")
        duplicateItem.target = self
        duplicateItem.representedObject = channelId
        duplicateItem.isEnabled = channelMutationEnabled
        menu.addItem(duplicateItem)

        menu.addItem(NSMenuItem.separator())

        let recoveryAction = channel.recoveryAction
        let reconnectItem = NSMenuItem(title: recoveryAction?.menuTitle ?? "Reconnect", action: #selector(contextMenuReconnect(_:)), keyEquivalent: "")
        reconnectItem.target = self
        reconnectItem.representedObject = channelId
        reconnectItem.isEnabled = channelMutationEnabled && recoveryAction != nil
        reconnectItem.toolTip = recoveryAction?.operatorGuidance
        menu.addItem(reconnectItem)

        menu.addItem(NSMenuItem.separator())

        // Pin/Unpin
        let isPinned = channelManager.pinnedChannelIds.contains(channelId)
        let pinTitle = isPinned ? "Unpin" : "Pin"
        let pinItem = NSMenuItem(title: pinTitle, action: #selector(contextMenuTogglePin(_:)), keyEquivalent: "")
        pinItem.target = self
        pinItem.representedObject = channelId
        pinItem.isEnabled = channelMutationEnabled
        menu.addItem(pinItem)

        let isMuted = apiServer?.isNotificationMuted(for: channelId) ?? false
        let muteTitle = isMuted ? "Unmute Notifications" : "Mute Notifications"
        let muteItem = NSMenuItem(title: muteTitle, action: #selector(contextMenuToggleNotificationMute(_:)), keyEquivalent: "")
        muteItem.target = self
        muteItem.representedObject = channelId
        muteItem.isEnabled = channelMutationEnabled
        menu.addItem(muteItem)

        menu.addItem(NSMenuItem.separator())

        let copyInfoItem = NSMenuItem(title: "Copy Session Info", action: #selector(contextMenuCopyInfo(_:)), keyEquivalent: "")
        copyInfoItem.target = self
        copyInfoItem.representedObject = channelId
        menu.addItem(copyInfoItem)

        return menu
    }

    @objc private func contextMenuClose(_ sender: NSMenuItem) {
        guard channelMutationEnabled else { return }
        guard let id = sender.representedObject as? UUID,
              let channel = channelManager.channel(for: id) else { return }

        if channel.state == .active {
            let alert = NSAlert()
            alert.messageText = "Close Channel"
            alert.informativeText = "The channel \"\(channel.displayLabel)\" is still active. Are you sure you want to close it?"
            alert.addButton(withTitle: "Close")
            alert.addButton(withTitle: "Cancel")
            alert.alertStyle = .warning

            if alert.runModal() != .alertFirstButtonReturn {
                return
            }
        }

        closeChannel(id: id)
    }

    @objc private func contextMenuRename(_ sender: NSMenuItem) {
        guard channelMutationEnabled else { return }
        guard let id = sender.representedObject as? UUID,
              let channel = channelManager.channel(for: id) else { return }

        let input = NSTextField(string: channel.displayLabel)
        input.placeholderString = "Channel name"
        input.frame = NSRect(x: 0, y: 0, width: 280, height: 24)

        let alert = NSAlert()
        alert.messageText = "Rename Channel"
        alert.informativeText = "Choose a display name for this channel. The running session is not changed."
        alert.accessoryView = input
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")

        guard alert.runModal() == .alertFirstButtonReturn,
              channelManager.renameChannel(id: id, to: input.stringValue) else { return }
        if id == activeChannelId {
            inputBox.setPlaceholderChannelName(channel.displayLabel)
        }
        refreshAllTabs()
    }

    @objc private func contextMenuDuplicate(_ sender: NSMenuItem) {
        guard channelMutationEnabled else { return }
        guard let id = sender.representedObject as? UUID,
              let duplicate = channelManager.duplicateChannel(id: id) else { return }
        duplicate.delegate = self
        configureChannelPresentation(duplicate)
        duplicate.activate()
        switchToChannel(duplicate.channelId)
    }

    @objc private func contextMenuReconnect(_ sender: NSMenuItem) {
        guard channelMutationEnabled else { return }
        guard let id = sender.representedObject as? UUID else { return }
        guard channelManager.recoverChannel(id: id) != nil else { return }
        refreshAllTabs()
    }

    @objc private func contextMenuTogglePin(_ sender: NSMenuItem) {
        guard channelMutationEnabled else { return }
        guard let id = sender.representedObject as? UUID else { return }
        channelManager.togglePin(id: id)
        refreshAllTabs()
        scheduleSaveState()
    }

    @objc private func contextMenuToggleNotificationMute(_ sender: NSMenuItem) {
        guard channelMutationEnabled else { return }
        guard let id = sender.representedObject as? UUID else { return }
        _ = apiServer?.toggleNotificationMuted(for: id)
        refreshAllTabs()
    }

    @objc private func contextMenuCopyInfo(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let channel = channelManager.channel(for: id) else { return }

        var info = "Label: \(channel.displayLabel)\nType: \(channel.channelType.rawValue)"
        if let sshChannel = channel as? SSHChannelController {
            info += "\nHost: \(sshChannel.profile.host ?? "N/A")"
            info += "\nUser: \(sshChannel.profile.user ?? "N/A")"
            info += "\nDirectory: \(sshChannel.profile.directory)"
            info += "\nCommand: \(sshChannel.profile.command)"
        }

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(info, forType: .string)
    }

    // MARK: - TabBarViewDelegate

    func tabBarView(_ tabBar: TabBarView, didSelectChannelWithId id: UUID) {
        switchToChannel(id)
    }

    func tabBarView(_ tabBar: TabBarView, contextMenuForChannelWithId id: UUID) -> NSMenu? {
        buildContextMenu(for: id)
    }

    // MARK: - SidebarViewDelegate

    func sidebarView(_ sidebar: SidebarView, didSelectChannelWithId id: UUID) {
        switchToChannel(id)
    }

    func sidebarView(_ sidebar: SidebarView, contextMenuForChannelWithId id: UUID) -> NSMenu? {
        return buildContextMenu(for: id)
    }

    // MARK: - SessionLauncherDelegate

    static func unifiedLauncherAction(
        for label: String,
        defaultDirectory: URL = DefaultWorkingDirectory.preferredURL
    ) -> UnifiedLauncherAction {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if let prompt = agentChannelPromptResult(fromInlineInput: trimmed, kindLabel: "Agent (OAuth)", defaultDirectory: defaultDirectory) {
            return trimmed.caseInsensitiveCompare("Agent (OAuth)") == .orderedSame ? .agentOAuthDraft : .agentOAuth(prompt)
        }
        if let prompt = agentChannelPromptResult(fromInlineInput: trimmed, kindLabel: "Agent (API Key)", defaultDirectory: defaultDirectory) {
            return trimmed.caseInsensitiveCompare("Agent (API Key)") == .orderedSame ? .agentAPIKeyDraft : .agentAPIKey(prompt)
        }

        switch trimmed.lowercased() {
        case "shell":
            return .shell
        case "agent oauth", "oauth agent":
            return .agentOAuthDraft
        case "agent api key", "api key agent":
            return .agentAPIKeyDraft
        case "group chat", "chat":
            return .groupChat
        case "bridge":
            return .bridge
        default:
            return .sessionProfile(label)
        }
    }

    static func unifiedLauncherAction(
        forBuiltInProfile profile: SessionProfile,
        defaultDirectory: URL = DefaultWorkingDirectory.preferredURL
    ) -> UnifiedLauncherAction {
        guard let index = SessionProfileManager.builtInProfiles.firstIndex(of: profile) else {
            var selected = profile
            if selected.connection == .local {
                selected.directory = defaultDirectory.path
            }
            return .profile(selected)
        }

        switch index {
        case 0:
            return .shell
        case 1:
            return .agentOAuthDraft
        case 2:
            return .agentAPIKeyDraft
        case 4:
            return .groupChat
        case 5:
            return .bridge
        default:
            var selected = profile
            if selected.connection == .local {
                selected.directory = defaultDirectory.path
            }
            return .profile(selected)
        }
    }

    private func performUnifiedLauncherAction(_ action: UnifiedLauncherAction, root: URL) {
        guard channelMutationEnabled else { return }
        switch action {
        case .shell:
            createShellChannelInDirectory(root)
        case .agentOAuthDraft:
            sessionLauncher.beginInlineAgentChannelDraft(kindLabel: "Agent (OAuth)", directory: root)
        case .agentAPIKeyDraft:
            sessionLauncher.beginInlineAgentChannelDraft(kindLabel: "Agent (API Key)", directory: root)
        case .agentOAuth(let prompt):
            createAgentChannel(authType: .oauth, prompt: prompt)
        case .agentAPIKey(let prompt):
            createAgentAPIKeyChannel(prompt: prompt)
        case .groupChat:
            createGroupChatChannel()
        case .bridge:
            createBridgeChannel()
        case .profile(let profile):
            launchSession(from: profile)
        case .sessionProfile(let label):
            guard let profileManager else { return }
            var profile = profileManager.resolve(label: label)
            if label.caseInsensitiveCompare("Claude") == .orderedSame {
                profile.directory = root.path
            }
            launchSession(from: profile)
        }
    }

    func sessionLauncherWillPresent(_ launcher: SessionLauncherView) {
        refreshLauncher()
    }

    func sessionLauncher(_ launcher: SessionLauncherView, didSelectBuiltInProfile profile: SessionProfile, root: URL) {
        performUnifiedLauncherAction(
            Self.unifiedLauncherAction(forBuiltInProfile: profile, defaultDirectory: root),
            root: root
        )
    }

    func sessionLauncher(_ launcher: SessionLauncherView, didSelectProfile profile: SessionProfile) {
        launchSession(from: profile)
    }

    func sessionLauncher(_ launcher: SessionLauncherView, didSelectRecentSession recent: RecentSession) {
        guard let profileManager else { return }
        launchSession(from: recent.profile ?? profileManager.resolve(label: recent.label))
    }

    func sessionLauncher(_ launcher: SessionLauncherView, didTypeNewName name: String) {
        let root = launcher.selectedRootURL
        performUnifiedLauncherAction(Self.unifiedLauncherAction(for: name, defaultDirectory: root), root: root)
    }

    func sessionLauncherDidRequestRefresh(_ launcher: SessionLauncherView) {
        Task {
            guard let profileManager else {
                launcher.completeRefresh(outcome: .unavailable("Session profiles are unavailable."))
                return
            }
            let result = await profileManager.refreshDiscoveredSessionsWithStatus()
            refreshLauncher()
            launcher.completeRefresh(outcome: result.outcome)
        }
    }

    // MARK: - ChannelControllerDelegate

    func channelDidReceiveOutput(_ channel: any ChannelController) {
        reactiveSnapshot.recordOutputEvent()
        if channel.channelId != self.activeChannelId {
            channel.hasUnread = true
            // Tabs stay in place — no reordering on output
            scheduleRefreshAllTabs()

            // Send desktop notification (use displayLabel instead of extracting full buffer)
            notificationService?.notifyIfNeeded(channel: channel, firstLine: channel.displayLabel)
        }
    }

    func channelStateDidChange(_ channel: any ChannelController, to state: ChannelState) {
        if state != .active {
            apiServer?.clearNotification(for: channel.channelId)
        }
        if channel.channelId == activeChannelId {
            publishActiveChannelStateToReactiveSnapshot(channel)
            applyComposerPresentation(for: channel, focusInput: false)
            applyInputPanelChrome()
            tabBar.skinContext = skinContext
            splitPaneManager.skinContext = skinContext
        }
        scheduleRefreshAllTabs()
        scheduleSaveState()
    }

    // MARK: - SplitPaneManagerDelegate

    func splitPaneManager(_ manager: SplitPaneManager, activePaneDidChange channelId: UUID?) {
        guard let channelId, channelId != activeChannelId else { return }
        activateChannel(channelId, updateSplitPane: false)
    }

    func recordAppearanceChange(_ settings: AppearanceConfig) {
        let config = configService.load()
        let old = config.appearance
        if old.themeName != settings.themeName {
            historyBuffer.recordSettingsChange(setting: "theme", oldValue: old.themeName ?? "Dark", newValue: settings.themeName ?? "Dark")
        }
        if old.fontFamily != settings.fontFamily {
            historyBuffer.recordSettingsChange(setting: "fontFamily", oldValue: old.fontFamily, newValue: settings.fontFamily)
        }
        if old.fontSize != settings.fontSize {
            historyBuffer.recordSettingsChange(setting: "fontSize", oldValue: "\(old.fontSize)", newValue: "\(settings.fontSize)")
        }
        if old.transparency != settings.transparency {
            historyBuffer.recordSettingsChange(setting: "transparency", oldValue: "\(old.transparency)", newValue: "\(settings.transparency)")
        }
        if old.skinName != settings.skinName {
            historyBuffer.recordSettingsChange(setting: "skin", oldValue: old.skinName ?? "Default", newValue: settings.skinName ?? "Default")
        }
        if old.customShaderPath != settings.customShaderPath {
            historyBuffer.recordSettingsChange(setting: "shader", oldValue: old.customShaderPath ?? "None", newValue: settings.customShaderPath ?? "None")
            recompileShader(path: settings.customShaderPath)
        }
    }

    private func recompileShader(path: String?) {
        guard let shaderPath = path else {
            cachedShader = nil
            refreshActiveChannelContent()
            return
        }
        let url: URL
        if shaderPath.hasPrefix("/") || shaderPath.hasPrefix("~") {
            url = URL(fileURLWithPath: (shaderPath as NSString).expandingTildeInPath)
        } else if let bundled = Bundle.module.url(
            forResource: (shaderPath as NSString).lastPathComponent.replacingOccurrences(of: ".glsl", with: ""),
            withExtension: "glsl"
        ) {
            url = bundled
        } else {
            url = URL(fileURLWithPath: shaderPath)
        }
        do {
            cachedShader = try ShaderCompiler().compile(glslPath: url)
        } catch {
            NSLog(
                "MainWindowController: shader compilation failed for '%@': %@",
                url.path,
                String(describing: error)
            )
            cachedShader = nil
        }
        // Re-show current channel with new (or no) compositor
        refreshActiveChannelContent()
    }
}
