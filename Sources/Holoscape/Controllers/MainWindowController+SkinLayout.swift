import AppKit

// MARK: - Skin Injection, Surfaces, Shape & App-Content Layout

extension MainWindowController {

    /// Resolve `window.background` + `window.titleBar` from the current
    /// skin context and apply them to the NSWindow. Called once at init
    /// and again whenever the skin context swaps. Fallback stays on the
    /// pre-skinning dark-purple background when the skin doesn't ship
    /// a `.color` fill for the `window.background` surface.
    func applyWindowSurfaces() {
        // Chrome-mode windows (ShapedBorderlessWindow) must keep
        // backgroundColor = .clear so NSNextStepFrame's backing layer
        // stays transparent. Setting it to the skin's declared background
        // color here would cause the frame-view layer to paint opaque
        // charcoal behind the content view's CAShapeLayer mask, making
        // cut corners render opaque instead of revealing the desktop.
        guard !(window is ShapedBorderlessWindow) else { return }
        let defaultSurface = SkinContext.defaultSurface(for: .windowBackground)
        let activeSurface = skinContext.currentState(for: .windowBackground)
        let usesDefaultFill: Bool
        switch (activeSurface.fill, defaultSurface.fill) {
        case (.color(let a), .color(let b)):
            usesDefaultFill = a == b
        case (.gradient(let da, let sa), .gradient(let db, let sb)):
            usesDefaultFill = da == db && sa == sb
        default:
            usesDefaultFill = false
        }
        let resolvedBg: NSColor
        if usesDefaultFill,
           let configuredBg = NSColor(hex: currentAppearance.backgroundColor.trimmingCharacters(in: .whitespacesAndNewlines)) {
            resolvedBg = configuredBg
        } else {
            resolvedBg = Self.resolveWindowBackground(from: skinContext)
        }
        window.isOpaque = resolvedBg.alphaComponent >= 1.0
        window.backgroundColor = resolvedBg
    }

    /// Pure helper: map a `SkinContext` to the NSColor that should land
    /// on `NSWindow.backgroundColor`. Extracted as a static seam so a
    /// unit test can exercise the mapping without constructing a real
    /// `MainWindowController`.
    static func resolveWindowBackground(from context: SkinContext) -> NSColor {
        let defaultBg = NSColor(hex: "#10151d") ?? .windowBackgroundColor
        let fill = context.currentState(for: .windowBackground).fill
        switch fill {
        case .color(let ns):
            return ns
        case .gradient(_, let stops):
            // Lowest-offset stop is the color visible in the traffic-lights
            // gap (top-of-gradient for a vertical direction).
            if let topStop = stops.min(by: { $0.offset < $1.offset }),
               let color = NSColor(hex: topStop.color) {
                return color
            }
            return defaultBg
        case .image:
            NSLog("MainWindowController: image fill for 'window.background' not supported — NSWindow can't sample an image. Falling back.")
            return defaultBg
        }
    }

    func applyInputPanelChrome() {
        inputResizeHandle.apply(skinContext: skinContext)

        inputContainer.wantsLayer = true
        inputContainer.drawsBackground = false
        inputContainer.backgroundColor = .clear
        inputContainer.borderType = .noBorder
        inputContainer.contentView.wantsLayer = true
        inputContainer.contentView.drawsBackground = false
        inputContainer.contentView.layer?.backgroundColor = NSColor.clear.cgColor
        inputContainer.contentView.layer?.isOpaque = false

        guard let layer = inputContainer.layer else { return }
        layer.isOpaque = false
        let resolved = skinContext.currentState(for: .inputBoxContainer)
        skinContext.applyFill(
            to: layer,
            from: resolved,
            backingScale: window.backingScaleFactor
        )
        skinContext.applyBorderAndCorner(to: layer, from: resolved)
        layer.masksToBounds = true
    }

    /// Swap the active skin. Rebuilds the `SkinContext`, re-injects into
    /// every chrome view, and re-applies window surfaces.
    func applySkin(_ surfaces: [SurfaceKey: SkinContext.ResolvedSurface]?) {
        applySkin(surfaces: surfaces, layout: nil, windowShape: nil, dragRegions: [])
    }

    /// Extended skin entry point for skins that carry layout, images,
    /// ninepatches, `windowShape`, and/or `dragRegions`.
    func applySkin(
        surfaces: [SurfaceKey: SkinContext.ResolvedSurface]?,
        layout: SkinLayoutDescriptor? = nil,
        images: [String: NSImage] = [:],
        ninepatches: [String: NinepatchSidecar] = [:],
        windowShape: ResolvedWindowShape?,
        dragRegions: [ResolvedDragRegion],
        syncAppearance: Bool = false
    ) {
        skinContext = Self.buildSkinContext(
            overriding: surfaces,
            reactive: reactiveSnapshot,
            images: images,
            ninepatches: ninepatches
        )
        tabBar.skinContext = skinContext
        sidebarView.skinContext = skinContext
        inputBox.skinContext = skinContext
        sessionLauncher.skinContext = skinContext
        splitPaneManager.skinContext = skinContext
        for channel in channelManager.allChannels() {
            if syncAppearance {
                configureChannelPresentation(channel)
            } else {
                applySkinContext(to: channel)
            }
        }
        applyInputPanelChrome()
        applyAppContentLayout(layout)
        applyWindowSurfaces()
        applyWindowShape(windowShape)

        currentDragRegionsNominal = dragRegions
        let scaledDrags = Self.scaleDragRegionsToWindow(
            dragRegions,
            nominalShape: windowShape,
            window: window
        )
        applyDragRegions(scaledDrags, shapeActive: windowShape != nil)
    }

    /// Scales drag regions to the window's current content bounds using
    /// `nominalShape?.nominalSize` as the source coordinate space.
    private static func scaleDragRegionsToWindow(
        _ regions: [ResolvedDragRegion],
        nominalShape: ResolvedWindowShape?,
        window: NSWindow
    ) -> [ResolvedDragRegion] {
        guard let shape = nominalShape else { return regions }
        guard let contentView = window.contentView else {
            NSLog("MainWindowController: scaleDragRegionsToWindow called with nil contentView — returning unscaled regions")
            return regions
        }
        return scaledDragRegions(
            regions,
            from: shape.nominalSize,
            to: contentView.bounds.size
        )
    }

    private func applyDragRegions(
        _ regions: [ResolvedDragRegion],
        shapeActive: Bool
    ) {
        currentDragRegionTracker?.teardown()
        currentDragRegionTracker = nil
        (window.contentView as? ShapedContentView)?.dragRegionTracker = nil

        currentDragOverlay?.removeFromSuperview()
        currentDragOverlay = nil

        guard shapedWindowController.featureFlagEnabled else {
            window.isMovableByWindowBackground = isChromeModeActive
            return
        }

        if regions.isEmpty {
            window.isMovableByWindowBackground = shapeActive || isChromeModeActive
            if shapeActive {
                installDragOverlay()
            }
            return
        }

        window.isMovableByWindowBackground = false
        guard let shapedView = window.contentView as? ShapedContentView else {
            NSLog("MainWindowController: drag regions declared but content view is not ShapedContentView — dropping")
            return
        }
        let tracker = DragRegionTracker(contentView: shapedView, regions: regions)
        tracker.install()
        shapedView.dragRegionTracker = tracker
        currentDragRegionTracker = tracker
    }

    private func installDragOverlay() {
        guard let contentView = window.contentView else {
            NSLog("MainWindowController: installDragOverlay skipped — window has no contentView")
            return
        }
        let stripHeight: CGFloat = 20
        let overlay = WindowDragOverlay(frame: NSRect(
            x: 0,
            y: contentView.bounds.maxY - stripHeight,
            width: contentView.bounds.width,
            height: stripHeight
        ))
        overlay.autoresizingMask = [.width, .minYMargin]
        contentView.addSubview(overlay, positioned: .above, relativeTo: nil)
        currentDragOverlay = overlay
    }

    /// Scale a `ResolvedWindowShape` from its nominal size to `target` bounds.
    static func scaledShape(_ shape: ResolvedWindowShape, to target: CGSize) -> ResolvedWindowShape {
        let nominal = shape.nominalSize
        guard case .polygons(let polys) = shape.kind else { return shape }
        let scaled = ShapedWindowController.scale(polygons: polys, from: nominal, to: target)
        return ResolvedWindowShape(kind: .polygons(scaled))
    }

    /// Scale resolved drag regions from `nominal` coordinates to `target` bounds.
    static func scaledDragRegions(
        _ regions: [ResolvedDragRegion],
        from nominal: CGSize,
        to target: CGSize
    ) -> [ResolvedDragRegion] {
        guard nominal.width > 0 && nominal.height > 0 else { return regions }
        return regions.map { region in
            ResolvedDragRegion(
                polygons: ShapedWindowController.scale(polygons: region.polygons, from: nominal, to: target),
                modifier: region.modifier
            )
        }
    }

    /// Recursively force a layer-backed display pass on every descendant after
    /// window reconstruction.
    private func forceRedisplay(_ view: NSView) {
        view.setNeedsDisplay(view.bounds)
        view.layer?.setNeedsDisplay()
        for subview in view.subviews {
            forceRedisplay(subview)
        }
    }

    private func applyWindowShape(_ targetShape: ResolvedWindowShape?) {
        guard shapedWindowController.featureFlagEnabled else {
            currentWindowShape = nil
            return
        }
        if targetShape == currentWindowShape { return }

        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        let isRectangularNow = currentWindowShape == nil
        let shouldReconstruct = isRectangularNow != (targetShape == nil)
        if shouldReconstruct {
            beginWindowReconstruction()
            defer { endWindowReconstruction() }
            guard let contentView = window.contentView else {
                NSLog("MainWindowController: applyWindowShape skipped — window has no contentView")
                return
            }
            let oldWindow = window
            let result = shapedWindowController.reconstructWindow(
                currentWindow: oldWindow,
                contentView: contentView,
                targetShape: targetShape
            )
            window = result.newWindow
            window.delegate = self

            if targetShape != nil && reduceTransparency {
                window.isOpaque = true
                window.backgroundColor = .systemGray
            }

            oldWindow.delegate = nil
            oldWindow.orderOut(nil)

            if let shape = targetShape {
                let nominal = shape.nominalSize
                if nominal.width > 0 && nominal.height > 0 {
                    window.contentMinSize = nominal
                    window.contentMaxSize = nominal
                    window.setContentSize(nominal)
                    window.styleMask.remove(.resizable)
                }
            } else {
                window.contentMinSize = Self.minimumWindowContentSize
                window.contentMaxSize = NSSize(
                    width: CGFloat.greatestFiniteMagnitude,
                    height: CGFloat.greatestFiniteMagnitude
                )
                window.styleMask.insert(.resizable)
            }

            if result.wasKey {
                window.makeKeyAndOrderFront(nil)
            } else {
                window.orderFront(nil)
            }

            if let contentView = window.contentView {
                contentView.needsLayout = true
                contentView.layoutSubtreeIfNeeded()
                contentView.setNeedsDisplay(contentView.bounds)
                forceRedisplay(contentView)
            }
        }

        if let shape = targetShape {
            guard let contentView = window.contentView else {
                NSLog("MainWindowController: cannot install shape mask — window has no contentView")
                currentWindowShape = targetShape
                return
            }
            contentView.wantsLayer = true

            let scaledShape = Self.scaledShape(shape, to: contentView.bounds.size)
            let maskLayer = shapedWindowController.buildMaskLayer(
                for: scaledShape,
                in: contentView.bounds
            )
            if case .polygons(let scaledPolygons) = scaledShape.kind,
               let shapedView = contentView as? ShapedContentView {
                shapedView.sampler = HitRegionSampler(polygons: scaledPolygons)
            }
            if reduceMotion {
                contentView.layer?.mask = maskLayer
            } else {
                maskLayer?.opacity = 0
                contentView.layer?.mask = maskLayer
                CATransaction.begin()
                CATransaction.setAnimationDuration(0.2)
                maskLayer?.opacity = 1
                CATransaction.commit()
            }
        } else {
            window.contentView?.layer?.mask = nil
            (window.contentView as? ShapedContentView)?.sampler = nil
        }

        currentWindowShape = targetShape
    }

    var isChromeModeActive: Bool {
        window is ShapedBorderlessWindow && currentChromeHostView != nil
    }

    /// Clear pre-v4 polygon shape / drag-region state before transitioning into
    /// v4 chrome mode so subsequent `applySkin(..., windowShape: nil, dragRegions: [])`
    /// does not treat the prior polygon state as exiting into a titled window.
    func clearPreV4ShapeState() {
        currentWindowShape = nil
        currentDragRegionsNominal = []
        currentDragRegionTracker?.teardown()
        currentDragRegionTracker = nil
        (window.contentView as? ShapedContentView)?.dragRegionTracker = nil
        currentDragOverlay?.removeFromSuperview()
        currentDragOverlay = nil
    }

    /// Atomic load-and-apply a skin by name, unregistering previous fonts only
    /// after the new composite load succeeds so failure leaves last-known-good state active.
    func reloadSkin(named name: String) {
        pendingReloadWorkItem?.cancel()
        pendingReloadWorkItem = nil

        do {
            let loaded = try skinEngine.loadComposite(named: name)
            skinEngine.unregisterFonts(currentFontBundle)
            currentFontBundle = loaded.fonts

            let baseAppearance = configService.load().appearance
            if let manifest = loaded.manifest {
                currentAppearance = skinEngine.apply(skin: manifest, to: baseAppearance)
            } else {
                currentAppearance = baseAppearance
            }

            if loaded.chrome != nil {
                applyChromeSkin(loaded)
                applySkin(
                    surfaces: loaded.surfaces,
                    layout: loaded.layout,
                    images: loaded.images,
                    ninepatches: loaded.ninepatches,
                    windowShape: nil,
                    dragRegions: [],
                    syncAppearance: true
                )
            } else {
                if window is ShapedBorderlessWindow {
                    teardownChromeSkin()
                }
                applySkin(
                    surfaces: loaded.surfaces,
                    layout: loaded.layout,
                    images: loaded.images,
                    ninepatches: loaded.ninepatches,
                    windowShape: loaded.windowShape,
                    dragRegions: loaded.dragRegions,
                    syncAppearance: true
                )
            }
            if let reason = loaded.validationBannerReason {
                NSLog("MainWindowController: \(reason)")
                if let host = window.contentView {
                    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                    SkinWarningBanner.show(
                        in: host,
                        reason: reason,
                        reduceMotion: reduceMotion
                    )
                }
            }
            watchedSkinName = name
            skinEngine.startWatching(skinName: name)
        } catch {
            NSLog("MainWindowController: reloadSkin('\(name)') failed: \(error) — keeping previous SkinContext")
        }
    }

    // MARK: - SkinEngineFileWatcherDelegate

    func skinEngineDidDetectChange(in directory: URL) {
        pendingReloadWorkItem?.cancel()
        let skinName = Self.skinName(
            forWatchedDirectory: directory,
            preferredName: watchedSkinName
        )
        let item = DispatchWorkItem { [weak self] in
            self?.reloadSkin(named: skinName)
        }
        pendingReloadWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: item)
    }

    static func skinName(
        forWatchedDirectory directory: URL,
        preferredName: String? = nil
    ) -> String {
        if let preferredName { return preferredName }
        guard directory.pathExtension.lowercased() == "wamp" else {
            return directory.lastPathComponent
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            return directory.lastPathComponent
        }
        return directory.deletingPathExtension().lastPathComponent
    }

    /// Pure helper: build the `SkinContext` the controller should hold
    /// given an optional surfaces map.
    static func buildSkinContext(
        overriding surfaces: [SurfaceKey: SkinContext.ResolvedSurface]?,
        reactive: ReactiveUniformSnapshot,
        images: [String: NSImage] = [:],
        ninepatches: [String: NinepatchSidecar] = [:]
    ) -> SkinContext {
        if let surfaces {
            return SkinContext(
                surfaces: surfaces,
                reactive: reactive,
                imageCache: images,
                ninepatches: ninepatches
            )
        }
        return SkinContext.builtInDefaults(reactive: reactive)
    }

    /// Top tab bar visibility follows the inverse of the sidebar.
    static func tabBarVisibility(forSidebarExpanded sidebarExpanded: Bool)
        -> (isHidden: Bool, height: CGFloat)
    {
        if sidebarExpanded {
            return (isHidden: true, height: 0)
        } else {
            return (isHidden: false, height: 32)
        }
    }

    /// Adjust `tabBarLeadingConstraint` so the tab bar never overlaps the traffic-light buttons.
    func updateTabBarLeading() {
        if isIslandsModeActive {
            guard tabBar.superview !== tabsIslandView?.contentView,
                  let screenContent = screenIslandView?.contentView,
                  tabBar.superview === screenContent else { return }
            guard let button = tabBarInsetReferenceButton() else {
                tabBarLeadingConstraint?.constant = 0
                return
            }
            let buttonFrame = button.convert(button.bounds, to: screenContent)
            let topStrip = CGRect(
                x: 0,
                y: max(0, screenContent.bounds.height - 36),
                width: screenContent.bounds.width,
                height: 36
            )
            tabBarLeadingConstraint?.constant = buttonFrame.intersects(topStrip) ? max(0, buttonFrame.maxX + 8) : 0
            return
        }

        guard let button = tabBarInsetReferenceButton() else {
            tabBarLeadingConstraint?.constant = (appContentHostContainer is InteriorView) ? 0 : 80
            return
        }
        let inset = button.convert(button.bounds, to: appContentHost).maxX + 8
        tabBarLeadingConstraint?.constant = max(0, inset)
    }

    private func tabBarInsetReferenceButton() -> NSButton? {
        if let zoom = window.standardWindowButton(.zoomButton) {
            return zoom
        }
        return chromeWindowControlButton(.zoomButton)
    }

    func chromeWindowControlButton(_ type: NSWindow.ButtonType) -> NSButton? {
        chromeWindowControlButtons[type]
    }

    /// Apply the internal sidebar's expanded/collapsed state and keep top tab bar mutually exclusive.
    func applySidebarState(animated: Bool) {
        let tabBarState = Self.tabBarVisibility(forSidebarExpanded: sidebarExpanded)
        let work = { [self] in
            if isIslandsModeActive {
                channelsIslandView?.isHidden = !sidebarExpanded
                tabsIslandView?.isHidden = tabBarState.isHidden
                tabBar.isHidden = tabBarState.isHidden
                if activeIslandsDescriptor?.tabs == nil {
                    tabBarHeightConstraint?.constant = tabBarState.height
                }
                return
            }
            if sidebarExpanded {
                splitView.setPosition(currentSidebarWidth, ofDividerAt: 0)
                sidebarContainer.isHidden = false
            } else {
                splitView.setPosition(0, ofDividerAt: 0)
                sidebarContainer.isHidden = true
            }
            tabBar.isHidden = tabBarState.isHidden
            tabBarHeightConstraint?.constant = tabBarState.height
        }
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                work()
            }
        } else {
            work()
        }
        refreshAllTabsNow()
    }

    private var currentSidebarWidth: CGFloat {
        max(activeSkinLayout?.channelVessel?.size ?? sidebarWidth, Self.minimumSidebarContentWidth)
    }

    var isIslandsModeActive: Bool {
        activeIslandsDescriptor != nil
    }

    func installStandardTabBarInAppContentHost() {
        NSLayoutConstraint.deactivate(tabBarHostConstraints)
        tabBarHostConstraints.removeAll()
        if tabBar.superview !== appContentHost {
            tabBar.removeFromSuperview()
            appContentHost.addSubview(tabBar)
        }
        if searchBar.superview !== appContentHost {
            searchBar.removeFromSuperview()
            appContentHost.addSubview(searchBar)
        }

        let leadingConstant: CGFloat = (appContentHostContainer is InteriorView) ? 0 : 80
        let tabBarLeading = tabBar.leadingAnchor.constraint(equalTo: appContentHost.leadingAnchor, constant: leadingConstant)
        self.tabBarLeadingConstraint = tabBarLeading
        let tabBarHeight = tabBarHeightConstraint ?? tabBar.heightAnchor.constraint(equalToConstant: 32)
        self.tabBarHeightConstraint = tabBarHeight
        tabBarHeight.constant = Self.tabBarVisibility(forSidebarExpanded: sidebarExpanded).height
        tabBarHeight.isActive = true

        searchBar.translatesAutoresizingMaskIntoConstraints = false
        searchBar.isHidden = !channelOutputSearchController.isPresented
        let searchHeight = searchBarHeightConstraint ?? searchBar.heightAnchor.constraint(equalToConstant: 0)
        self.searchBarHeightConstraint = searchHeight
        searchHeight.constant = channelOutputSearchController.isPresented ? 34 : 0
        searchHeight.isActive = true

        let constraints = [
            tabBar.topAnchor.constraint(equalTo: appContentHost.topAnchor),
            tabBarLeading,
            tabBar.trailingAnchor.constraint(equalTo: appContentHost.trailingAnchor),
            tabBarHeight,
            searchBar.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            searchBar.leadingAnchor.constraint(equalTo: appContentHost.leadingAnchor),
            searchBar.trailingAnchor.constraint(equalTo: appContentHost.trailingAnchor),
            searchHeight,
        ]
        NSLayoutConstraint.activate(constraints)
        tabBarHostConstraints = constraints

        if let bodyTop = appContentBodyTopConstraint {
            bodyTop.isActive = false
        }
        let bodyBelowSearch = appContentBodyGuide.topAnchor.constraint(equalTo: searchBar.bottomAnchor)
        bodyBelowSearch.isActive = true
        appContentBodyTopConstraint = bodyBelowSearch
    }

    func installStandardRightPaneContentLayout() {
        NSLayoutConstraint.deactivate(rightPaneContentLayoutConstraints)
        rightPaneContentLayoutConstraints.removeAll()

        for child in [splitPaneManager, inputResizeHandle, inputContainer, inputUnavailableView, composerModeControl] {
            if child.superview !== rightPaneContentHost {
                child.removeFromSuperview()
                rightPaneContentHost.addSubview(child)
            }
        }

        let handleHeight = inputResizeHandleHeightConstraint ?? inputResizeHandle.heightAnchor.constraint(equalToConstant: inputResizeHandleHeight)
        self.inputResizeHandleHeightConstraint = handleHeight
        let ihc = inputHeightConstraint ?? inputContainer.heightAnchor.constraint(equalToConstant: inputMinHeight)
        self.inputHeightConstraint = ihc
        ihc.isActive = true

        let constraints = [
            splitPaneManager.topAnchor.constraint(equalTo: rightPaneContentHost.topAnchor),
            splitPaneManager.leadingAnchor.constraint(equalTo: rightPaneContentHost.leadingAnchor),
            splitPaneManager.trailingAnchor.constraint(equalTo: rightPaneContentHost.trailingAnchor),
            splitPaneManager.bottomAnchor.constraint(equalTo: inputResizeHandle.topAnchor),

            inputResizeHandle.leadingAnchor.constraint(equalTo: rightPaneContentHost.leadingAnchor),
            inputResizeHandle.trailingAnchor.constraint(equalTo: rightPaneContentHost.trailingAnchor),
            inputResizeHandle.bottomAnchor.constraint(equalTo: inputContainer.topAnchor),
            handleHeight,

            inputContainer.leadingAnchor.constraint(equalTo: rightPaneContentHost.leadingAnchor),
            inputContainer.trailingAnchor.constraint(equalTo: rightPaneContentHost.trailingAnchor),
            inputContainer.bottomAnchor.constraint(equalTo: composerModeControl.topAnchor),
            inputUnavailableView.leadingAnchor.constraint(equalTo: inputContainer.leadingAnchor),
            inputUnavailableView.trailingAnchor.constraint(equalTo: inputContainer.trailingAnchor),
            inputUnavailableView.bottomAnchor.constraint(equalTo: inputContainer.bottomAnchor),
            inputUnavailableView.heightAnchor.constraint(equalTo: inputContainer.heightAnchor),
            composerModeControl.leadingAnchor.constraint(equalTo: rightPaneContentHost.leadingAnchor, constant: 12),
            composerModeControl.trailingAnchor.constraint(equalTo: rightPaneContentHost.trailingAnchor, constant: -12),
            composerModeControl.bottomAnchor.constraint(equalTo: rightPaneContentHost.bottomAnchor, constant: -8),
            composerModeControl.heightAnchor.constraint(equalToConstant: 30),
        ]
        NSLayoutConstraint.activate(constraints)
        rightPaneContentLayoutConstraints = constraints
    }

    func applyAppContentLayout(_ proposedLayout: SkinLayoutDescriptor?) {
        guard !splitView.subviews.isEmpty else { return }

        if let islands = proposedLayout?.islands {
            if isChromeModeActive, let interior = currentChromeInteriorView {
                activeSkinLayout = proposedLayout
                installIslandsLayout(islands, in: interior)
                interior.layoutSubtreeIfNeeded()
                applySidebarState(animated: false)
                syncComposerStateAfterLayoutChange()
                updateTabBarLeading()
                return
            }
            NSLog("MainWindowController: layout.islands ignored outside active v4 chrome mode")
        }

        if isIslandsModeActive {
            teardownFreeformIslands()
        }

        let layout = proposedLayout?.islands != nil ? nil : normalizedSkinLayout(proposedLayout)
        activeSkinLayout = layout

        if let layout {
            installVesselSidebar(layout.channelVessel!)
            installVesselRightPane(screen: layout.screenVessel!, seam: layout.seam!)
        } else {
            installLegacySidebar()
            installLegacyRightPane()
        }

        splitView.layoutSubtreeIfNeeded()
        applySidebarState(animated: false)
        syncComposerStateAfterLayoutChange()
        updateTabBarLeading()
    }

    private func installIslandsLayout(_ islands: SkinIslandsDescriptor, in interior: InteriorView) {
        clearSidebarHost()
        clearRightPaneHost()
        teardownFreeformIslands(restoreStandardLayout: false)

        splitView.isHidden = true
        let sampler = (window.contentView as? ShapedContentView)?.alphaSampler

        func makeIsland(role: String, descriptor: IslandDescriptor) -> FreeformIslandView {
            let island = FreeformIslandView(role: role, descriptor: descriptor, alphaSampler: sampler)
            island.frame = FreeformIslandView.frameInInterior(
                islandRect: descriptor.rect,
                interiorRect: interior.interiorRect
            )
            interior.addSubview(island)
            return island
        }

        let channels = makeIsland(role: "channels", descriptor: islands.channels)
        let screen = makeIsland(role: "screen", descriptor: islands.screen)
        let composer = islands.composer.map { makeIsland(role: "composer", descriptor: $0) }
        let tabs = islands.tabs.map { makeIsland(role: "tabs", descriptor: $0) }

        channelsIslandView = channels
        screenIslandView = screen
        composerIslandView = composer
        tabsIslandView = tabs
        activeIslandsDescriptor = islands

        var activated: [NSLayoutConstraint] = []

        channels.contentView.addSubview(sessionLauncher)
        channels.contentView.addSubview(sidebarView)
        activated.append(contentsOf: [
            sessionLauncher.topAnchor.constraint(equalTo: channels.contentView.topAnchor),
            sessionLauncher.leadingAnchor.constraint(equalTo: channels.contentView.leadingAnchor),
            sessionLauncher.trailingAnchor.constraint(equalTo: channels.contentView.trailingAnchor),
            sessionLauncher.heightAnchor.constraint(equalToConstant: launcherHeight),
            sidebarView.topAnchor.constraint(equalTo: sessionLauncher.bottomAnchor),
            sidebarView.leadingAnchor.constraint(equalTo: channels.contentView.leadingAnchor),
            sidebarView.trailingAnchor.constraint(equalTo: channels.contentView.trailingAnchor),
            sidebarView.bottomAnchor.constraint(equalTo: channels.contentView.bottomAnchor),
        ])

        NSLayoutConstraint.deactivate(tabBarHostConstraints)
        tabBarHostConstraints.removeAll()
        tabBar.removeFromSuperview()
        searchBar.removeFromSuperview()
        let screenContent = screen.contentView
        searchBar.translatesAutoresizingMaskIntoConstraints = false
        searchBar.isHidden = !channelOutputSearchController.isPresented
        let searchHeight = searchBarHeightConstraint ?? searchBar.heightAnchor.constraint(equalToConstant: 0)
        searchBarHeightConstraint = searchHeight
        searchHeight.constant = channelOutputSearchController.isPresented ? 34 : 0
        let screenContentTop: NSLayoutYAxisAnchor
        if let tabs {
            tabBarHeightConstraint?.isActive = false
            tabs.contentView.addSubview(tabBar)
            tabs.contentView.addSubview(searchBar)
            let tabBarHeight = tabBar.heightAnchor.constraint(equalToConstant: 32)
            self.tabBarHeightConstraint = tabBarHeight
            activated.append(contentsOf: [
                tabBar.topAnchor.constraint(equalTo: tabs.contentView.topAnchor),
                tabBar.leadingAnchor.constraint(equalTo: tabs.contentView.leadingAnchor),
                tabBar.trailingAnchor.constraint(equalTo: tabs.contentView.trailingAnchor),
                tabBarHeight,
                searchBar.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
                searchBar.leadingAnchor.constraint(equalTo: tabs.contentView.leadingAnchor),
                searchBar.trailingAnchor.constraint(equalTo: tabs.contentView.trailingAnchor),
                searchHeight,
            ])
            screenContentTop = screenContent.topAnchor
        } else {
            screenContent.addSubview(tabBar)
            screenContent.addSubview(searchBar)
            let leading = tabBar.leadingAnchor.constraint(equalTo: screenContent.leadingAnchor, constant: 0)
            self.tabBarLeadingConstraint = leading
            let tabBarHeight = tabBarHeightConstraint ?? tabBar.heightAnchor.constraint(equalToConstant: 32)
            self.tabBarHeightConstraint = tabBarHeight
            tabBarHeight.isActive = true
            activated.append(contentsOf: [
                tabBar.topAnchor.constraint(equalTo: screenContent.topAnchor),
                leading,
                tabBar.trailingAnchor.constraint(equalTo: screenContent.trailingAnchor),
                tabBarHeight,
                searchBar.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
                searchBar.leadingAnchor.constraint(equalTo: screenContent.leadingAnchor),
                searchBar.trailingAnchor.constraint(equalTo: screenContent.trailingAnchor),
                searchHeight,
            ])
            screenContentTop = searchBar.bottomAnchor
        }

        if let composer {
            NSLayoutConstraint.deactivate(rightPaneContentLayoutConstraints)
            rightPaneContentLayoutConstraints.removeAll()
            rightPaneContentHost.removeFromSuperview()
            for v in [splitPaneManager, inputResizeHandle, inputContainer, inputUnavailableView, composerModeControl] {
                v.removeFromSuperview()
            }

            screenContent.addSubview(splitPaneManager)
            activated.append(contentsOf: [
                splitPaneManager.topAnchor.constraint(equalTo: screenContentTop),
                splitPaneManager.leadingAnchor.constraint(equalTo: screenContent.leadingAnchor),
                splitPaneManager.trailingAnchor.constraint(equalTo: screenContent.trailingAnchor),
                splitPaneManager.bottomAnchor.constraint(equalTo: screenContent.bottomAnchor),
            ])

            let composerContent = composer.contentView
            composerContent.addSubview(inputContainer)
            composerContent.addSubview(inputUnavailableView)
            composerContent.addSubview(composerModeControl)
            activated.append(contentsOf: [
                inputContainer.leadingAnchor.constraint(equalTo: composerContent.leadingAnchor),
                inputContainer.trailingAnchor.constraint(equalTo: composerContent.trailingAnchor),
                inputContainer.topAnchor.constraint(greaterThanOrEqualTo: composerContent.topAnchor),
                inputContainer.bottomAnchor.constraint(equalTo: composerModeControl.topAnchor, constant: -2),
                inputUnavailableView.leadingAnchor.constraint(equalTo: inputContainer.leadingAnchor),
                inputUnavailableView.trailingAnchor.constraint(equalTo: inputContainer.trailingAnchor),
                inputUnavailableView.bottomAnchor.constraint(equalTo: inputContainer.bottomAnchor),
                inputUnavailableView.heightAnchor.constraint(equalTo: inputContainer.heightAnchor),
                composerModeControl.leadingAnchor.constraint(equalTo: composerContent.leadingAnchor, constant: 12),
                composerModeControl.trailingAnchor.constraint(equalTo: composerContent.trailingAnchor, constant: -12),
                composerModeControl.bottomAnchor.constraint(equalTo: composerContent.bottomAnchor, constant: -4),
                composerModeControl.heightAnchor.constraint(equalToConstant: 30),
            ])
        } else {
            installStandardRightPaneContentLayout()
            rightPaneContentHost.removeFromSuperview()
            screenContent.addSubview(rightPaneContentHost)
            activated.append(contentsOf: [
                rightPaneContentHost.topAnchor.constraint(equalTo: screenContentTop),
                rightPaneContentHost.leadingAnchor.constraint(equalTo: screenContent.leadingAnchor),
                rightPaneContentHost.trailingAnchor.constraint(equalTo: screenContent.trailingAnchor),
                rightPaneContentHost.bottomAnchor.constraint(equalTo: screenContent.bottomAnchor),
            ])
        }

        NSLayoutConstraint.activate(activated)
        islandsConstraints = activated
    }

    /// Removes active freeform islands, optionally re-attaching standard tab-bar
    /// and right-pane layout constraints.
    func teardownFreeformIslands(restoreStandardLayout: Bool = true) {
        let hasIslands = isIslandsModeActive
            || channelsIslandView != nil
            || screenIslandView != nil
            || composerIslandView != nil
            || tabsIslandView != nil
        guard hasIslands else { return }

        NSLayoutConstraint.deactivate(islandsConstraints)
        islandsConstraints.removeAll()
        activeIslandsDescriptor = nil

        sessionLauncher.removeFromSuperview()
        sidebarView.removeFromSuperview()
        rightPaneContentHost.removeFromSuperview()
        for view in [channelsIslandView, screenIslandView, composerIslandView, tabsIslandView].compactMap({ $0 }) {
            view.removeFromSuperview()
        }
        channelsIslandView = nil
        screenIslandView = nil
        composerIslandView = nil
        tabsIslandView = nil

        splitView.isHidden = false
        if restoreStandardLayout {
            installStandardTabBarInAppContentHost()
            installStandardRightPaneContentLayout()
        }
    }

    private func syncComposerStateAfterLayoutChange() {
        if let id = activeChannelId, let channel = channelManager.channel(for: id) {
            applyComposerPresentation(for: channel, focusInput: false)
            return
        }
        let hideResizeHandle = isIslandsModeActive
        inputResizeHandle.isHidden = hideResizeHandle
        inputResizeHandleHeightConstraint?.constant = hideResizeHandle ? 0 : inputResizeHandleHeight
        if !inputContainer.isHidden {
            inputHeightConstraint?.constant = clampedComposerInputHeight(userInputPanelHeight ?? inputMinHeight)
        }
    }

    private func normalizedSkinLayout(_ proposedLayout: SkinLayoutDescriptor?) -> SkinLayoutDescriptor? {
        guard let proposedLayout else { return nil }
        let normalized = proposedLayout.withNormalizedSeam()

        guard let channel = normalized.channelVessel,
              let screen = normalized.screenVessel,
              let seam = normalized.seam else {
            NSLog("MainWindowController: skin layout missing channelVessel/screenVessel/seam or vesselGap; falling back to legacy layout")
            return nil
        }
        switch channel.dock {
        case .left:
            break
        case .unsupported(let raw):
            NSLog("MainWindowController: unsupported channel vessel dock '\(raw)'; falling back to legacy layout")
            return nil
        }
        switch channel.variant ?? .plain {
        case .plain, .mercuryControlSpine:
            break
        case .unsupported(let raw):
            NSLog("MainWindowController: unsupported channel vessel variant '\(raw)'; falling back to legacy layout")
            return nil
        }
        switch channel.verticalAlign ?? .top {
        case .top, .center, .bottom:
            break
        case .unsupported(let raw):
            NSLog("MainWindowController: unsupported channel vessel verticalAlign '\(raw)'; falling back to legacy layout")
            return nil
        }
        if let height = channel.height, height <= 0 {
            NSLog("MainWindowController: channel vessel height must be positive; falling back to legacy layout")
            return nil
        }
        if seam.thickness < 0 {
            NSLog("MainWindowController: vessel gap/seam thickness must be non-negative; falling back to legacy layout")
            return nil
        }
        switch screen.variant ?? .plain {
        case .plain, .mercuryScreenBody:
            break
        case .unsupported(let raw):
            NSLog("MainWindowController: unsupported screen vessel variant '\(raw)'; falling back to legacy layout")
            return nil
        }
        switch seam.style {
        case .flat, .mechanical:
            break
        case .unsupported(let raw):
            NSLog("MainWindowController: unsupported seam style '\(raw)'; falling back to legacy layout")
            return nil
        }
        return normalized
    }

    private func clearSidebarHost() {
        NSLayoutConstraint.deactivate(sidebarLegacyConstraints)
        sidebarLegacyConstraints.removeAll()
        NSLayoutConstraint.deactivate(sidebarVesselConstraints)
        sidebarVesselConstraints.removeAll()
        channelVesselView.removeFromSuperview()
        sessionLauncher.removeFromSuperview()
        sidebarView.removeFromSuperview()
    }

    private func clearRightPaneHost() {
        NSLayoutConstraint.deactivate(rightPaneVesselInnerConstraints)
        rightPaneVesselInnerConstraints.removeAll()
        NSLayoutConstraint.deactivate(rightPaneVesselConstraints)
        rightPaneVesselConstraints.removeAll()
        NSLayoutConstraint.deactivate(rightPaneLegacyConstraints)
        rightPaneLegacyConstraints.removeAll()
        vesselSeamView.removeFromSuperview()
        screenVesselView.removeFromSuperview()
        rightPaneVesselContainer.removeFromSuperview()
        rightPaneContentHost.removeFromSuperview()
    }

    private func installLegacySidebar() {
        clearSidebarHost()

        sidebarContainer.addSubview(sessionLauncher)
        sidebarContainer.addSubview(sidebarView)
        let constraints = [
            sessionLauncher.topAnchor.constraint(equalTo: sidebarContainer.topAnchor),
            sessionLauncher.leadingAnchor.constraint(equalTo: sidebarContainer.leadingAnchor),
            sessionLauncher.trailingAnchor.constraint(equalTo: sidebarContainer.trailingAnchor),
            sessionLauncher.heightAnchor.constraint(equalToConstant: launcherHeight),
            sidebarView.topAnchor.constraint(equalTo: sessionLauncher.bottomAnchor),
            sidebarView.leadingAnchor.constraint(equalTo: sidebarContainer.leadingAnchor),
            sidebarView.trailingAnchor.constraint(equalTo: sidebarContainer.trailingAnchor),
            sidebarView.bottomAnchor.constraint(equalTo: sidebarContainer.bottomAnchor),
        ]
        NSLayoutConstraint.activate(constraints)
        sidebarLegacyConstraints = constraints
    }

    private func installVesselSidebar(_ layout: ChannelVesselLayoutDescriptor) {
        clearSidebarHost()

        // Mount launcher and sidebar inside `channelVesselView` BEFORE calling
        // `apply(layout:)` because `apply(layout:)` refreshes internal constraints.
        channelVesselView.mountLauncher(sessionLauncher)
        channelVesselView.mountSidebar(sidebarView)
        channelVesselView.apply(layout: layout)
        sidebarContainer.addSubview(channelVesselView)
        var constraints = [
            channelVesselView.leadingAnchor.constraint(equalTo: sidebarContainer.leadingAnchor),
            channelVesselView.trailingAnchor.constraint(equalTo: sidebarContainer.trailingAnchor),
        ]
        if let height = layout.height {
            constraints.append(channelVesselView.heightAnchor.constraint(equalToConstant: height))
            let offset = layout.verticalOffset ?? 0
            switch layout.verticalAlign ?? .top {
            case .top:
                constraints.append(channelVesselView.topAnchor.constraint(equalTo: sidebarContainer.topAnchor, constant: offset))
            case .center:
                constraints.append(channelVesselView.centerYAnchor.constraint(equalTo: sidebarContainer.centerYAnchor, constant: offset))
            case .bottom:
                constraints.append(channelVesselView.bottomAnchor.constraint(equalTo: sidebarContainer.bottomAnchor, constant: -offset))
            case .unsupported:
                constraints.append(channelVesselView.topAnchor.constraint(equalTo: sidebarContainer.topAnchor, constant: offset))
            }
        } else {
            constraints.append(channelVesselView.topAnchor.constraint(equalTo: sidebarContainer.topAnchor))
            constraints.append(channelVesselView.bottomAnchor.constraint(equalTo: sidebarContainer.bottomAnchor))
        }
        NSLayoutConstraint.activate(constraints)
        sidebarVesselConstraints = constraints
    }

    private func installLegacyRightPane() {
        clearRightPaneHost()

        rightPane.addSubview(rightPaneContentHost)
        let constraints = [
            rightPaneContentHost.topAnchor.constraint(equalTo: rightPane.topAnchor),
            rightPaneContentHost.leadingAnchor.constraint(equalTo: rightPane.leadingAnchor),
            rightPaneContentHost.trailingAnchor.constraint(equalTo: rightPane.trailingAnchor),
            rightPaneContentHost.bottomAnchor.constraint(equalTo: rightPane.bottomAnchor),
        ]
        NSLayoutConstraint.activate(constraints)
        rightPaneLegacyConstraints = constraints
    }

    private func installVesselRightPane(
        screen: ScreenVesselLayoutDescriptor,
        seam: SeamLayoutDescriptor
    ) {
        clearRightPaneHost()

        screenVesselView.apply(layout: screen)
        vesselSeamView.apply(style: seam.style)

        rightPane.addSubview(rightPaneVesselContainer)
        let containerConstraints = [
            rightPaneVesselContainer.topAnchor.constraint(equalTo: rightPane.topAnchor),
            rightPaneVesselContainer.leadingAnchor.constraint(equalTo: rightPane.leadingAnchor),
            rightPaneVesselContainer.trailingAnchor.constraint(equalTo: rightPane.trailingAnchor),
            rightPaneVesselContainer.bottomAnchor.constraint(equalTo: rightPane.bottomAnchor),
        ]
        NSLayoutConstraint.activate(containerConstraints)
        rightPaneVesselConstraints = containerConstraints

        rightPaneVesselContainer.addSubview(vesselSeamView)
        rightPaneVesselContainer.addSubview(screenVesselView)
        let innerConstraints = [
            vesselSeamView.topAnchor.constraint(equalTo: rightPaneVesselContainer.topAnchor),
            vesselSeamView.leadingAnchor.constraint(equalTo: rightPaneVesselContainer.leadingAnchor),
            vesselSeamView.bottomAnchor.constraint(equalTo: rightPaneVesselContainer.bottomAnchor),
            vesselSeamView.widthAnchor.constraint(equalToConstant: seam.thickness),
            screenVesselView.topAnchor.constraint(equalTo: rightPaneVesselContainer.topAnchor),
            screenVesselView.leadingAnchor.constraint(equalTo: vesselSeamView.trailingAnchor),
            screenVesselView.trailingAnchor.constraint(equalTo: rightPaneVesselContainer.trailingAnchor),
            screenVesselView.bottomAnchor.constraint(equalTo: rightPaneVesselContainer.bottomAnchor),
        ]
        NSLayoutConstraint.activate(innerConstraints)
        rightPaneVesselInnerConstraints = innerConstraints
        screenVesselView.mountContent(rightPaneContentHost)
    }

    @objc func toggleSidebar() {
        sidebarExpanded.toggle()
        applySidebarState(animated: true)

        var config = configService.load()
        config.sidebarExpanded = sidebarExpanded
        configService.save(config)
    }

    /// Rebuild the window mask, hit sampler, and drag tracker when the shaped
    /// main window resizes.
    @objc func windowDidResizeForShape(_ notification: Notification) {
        guard let resized = notification.object as? NSWindow, resized === window else { return }
        guard shapedWindowController.featureFlagEnabled else { return }
        guard let shape = currentWindowShape else { return }
        guard let contentView = window.contentView else { return }

        let scaledShape = Self.scaledShape(shape, to: contentView.bounds.size)
        let maskLayer = shapedWindowController.buildMaskLayer(
            for: scaledShape,
            in: contentView.bounds
        )
        contentView.layer?.mask = maskLayer

        if case .polygons(let scaledPolygons) = scaledShape.kind,
           let shapedView = contentView as? ShapedContentView {
            shapedView.sampler = HitRegionSampler(polygons: scaledPolygons)
        }

        let scaledDrags = Self.scaleDragRegionsToWindow(
            currentDragRegionsNominal,
            nominalShape: shape,
            window: window
        )
        applyDragRegions(scaledDrags, shapeActive: true)
    }
}
