import AppKit

// MARK: - Chrome v4 mode branch
//
// PR #6 (Task Group 11) — `applyChromeSkin` + window reconstruction.
//
// Routes v4 chrome skins through a freshly-constructed borderless
// transparent window. PR #1's Risk #1 investigation
// (`docs/research/chrome-risk1-transparency-findings.md`) proved that
// AppKit locks in opaque window backing at construction time; a
// titled window cannot be retrofitted into transparency via property
// flips, so the branch constructs a new `ShapedBorderlessWindow`
// from birth and migrates state into it (delegate, child windows,
// first responder).
//
// The existing pre-v4 `applyWindowShape` branch still runs for every
// v1/v2/v3 skin — this branch only fires when `loaded.chrome != nil`
// (Req 16.1 backward-compat invariant).

extension MainWindowController {

    // MARK: - Public entry point

    /// v4 chrome entry point. Called by `reloadSkin` when
    /// `loaded.chrome != nil` and a baked Base_Layer + validator
    /// result are available. Reconstructs the window as borderless
    /// transparent (if not already), installs `ChromeHostView` and
    /// `InteriorView` under the content view, and reattaches the
    /// controller-owned app host into `InteriorView`.
    ///
    /// A validation-fatal skin (Req 12.8) arrives here with
    /// `loaded.chrome == nil` + `validationBannerReason != nil` —
    /// callers handle that case via the existing `applySkin` path.
    /// This method is only invoked when `loaded.chrome != nil`.
    func applyChromeSkin(_ loaded: LoadedSkin) {
        guard let chrome = loaded.chrome, let baseImage = loaded.baseImage else {
            assertionFailure("applyChromeSkin: caller precondition violated — chrome/baseImage nil")
            NSLog("MainWindowController: applyChromeSkin called without chrome/baseImage — caller should route through applySkin")
            return
        }

        let previousResponder = window.firstResponder
        teardownActiveChromeOverlays(restoreStandardLayout: loaded.layout?.islands == nil)
        let nominal = NSSize(width: chrome.width, height: chrome.height)
        let newWindow = reconstructAsBorderlessTransparent(size: nominal)

        // Tear down any pre-existing CA-mask state on the new
        // window's content view. The reconstruction path above did
        // not inherit a mask (new window, new content), but future
        // callers reconstructing FROM an already-masked state would
        // leave stale mask + sampler behind without this call.
        tearDownOldCAMaskPath(on: newWindow)

        guard let shapedContent = newWindow.contentView as? ShapedContentView else {
            NSLog("MainWindowController: chrome mode reconstruction produced a non-ShapedContentView root — aborting chrome install")
            return
        }

        let hostView = installChromeHostView(
            chrome: chrome,
            baseImage: baseImage,
            animationImages: loaded.images,
            in: shapedContent
        )
        installValidatedChromeAnimations(from: loaded, into: hostView)
        let debugShape: WindowShapeDescriptor?
        if case .polygons(let polygons) = loaded.windowShape?.kind {
            debugShape = WindowShapeDescriptor(kind: .polygons, polygons: polygons, maskPath: nil)
        } else {
            debugShape = nil
        }
        installChromeDebugOverlayIfEnabled(
            chrome: chrome,
            baseImage: baseImage,
            windowShape: debugShape,
            into: hostView
        )
        let interior = installInteriorView(
            interiorRect: chrome.interiorRect,
            interiorPath: chrome.interiorPath,
            in: shapedContent
        )

        // Install a content-view mask derived from Base_Layer alpha.
        // Without a mask, AppKit paints an opaque backing store even
        // when the PNG itself has transparent pixels. Using the actual
        // alpha channel lets a skin draw separate visual masses inside
        // one NSWindow: transparent gaps stay transparent instead of
        // being forced back into a single rounded slab.
        installChromeSilhouetteMask(
            on: shapedContent,
            size: nominal,
            baseImage: baseImage,
            cornerRadius: 16
        )

        currentChromeHostView = hostView
        currentChromeInteriorView = interior
        attachAppContentHost(to: interior)
        if loaded.layout?.islands == nil {
            interior.layoutSubtreeIfNeeded()
        }
        let chromeLayout = loaded.layout?.withNormalizedSeam()

        // Lock nominal size so chrome coords map 1:1 to the content
        // view. v4 chrome is fixed-size by construction (Req 3.6).
        newWindow.contentMinSize = nominal
        newWindow.contentMaxSize = nominal
        newWindow.setContentSize(nominal)
        newWindow.styleMask.remove(.resizable)

        // Keep AppKit's background-drag flag on as a harmless fallback,
        // but do not rely on it. The chrome window is populated by
        // app-content subviews, and those subviews usually win hit
        // testing before "window background" ever sees a mouseDown.
        // Dedicated invisible overlays below provide the reliable drag
        // targets users can actually grab.
        newWindow.isMovableByWindowBackground = true
        installChromeDragHandles(
            in: shapedContent,
            chrome: chrome,
            layout: chromeLayout
        )

        // Add detached traffic-light buttons so the user can close,
        // minimise, and fullscreen a chrome-mode window. Borderless
        // windows have no system titlebar buttons; we create them
        // via the class-method factory, position them at the
        // standard macOS location, and wire them through the
        // explicit handlers on the controller so these detached
        // buttons do not depend on titlebar-specific responder-chain
        // wiring that only exists for AppKit-managed title bars.
        //
        // AppKit does not provide titlebar-group hover coordination for
        // detached controls, so install a lightweight overlay that restores the
        // familiar close/minimize/zoom glyphs while retaining system-drawn
        // button colors and press states.
        installWindowControlButtons(
            in: shapedContent,
            chrome: chrome,
            layout: chromeLayout
        )
        updateChromeDragExclusions(in: shapedContent)

        // Restore first responder AFTER reparenting — the captured
        // responder's `window` now resolves to `newWindow` if it's
        // an `NSView` descendant of the reparented subtree. A
        // responder that didn't survive reparenting (unlikely; the
        // app content is a single cohesive tree) is silently
        // skipped rather than crashing `makeFirstResponder`.
        if let responder = previousResponder as? NSView,
           responder.window === newWindow {
            newWindow.makeFirstResponder(responder)
        }

        DispatchQueue.main.async { [weak self] in
            self?.updateTabBarLeading()
        }
    }

    /// Add close / miniaturise / fullscreen buttons to a borderless
    /// chrome window's content view.
    ///
    /// `NSWindow.standardWindowButton(_:for:)` (the class method) creates
    /// a standalone button styled identically to the system traffic lights
    /// but unconnected to any titlebar view.
    ///
    /// Default placement mirrors standard macOS traffic lights. Vessel
    /// skins can shift the group to a skin-painted landing dock on the
    /// main body so controls do not visually belong to the side panel.
    func installWindowControlButtons(
        in contentView: NSView,
        chrome: ChromeDescriptor,
        layout: SkinLayoutDescriptor?
    ) {
        chromeWindowControlHoverGroup?.invalidate()
        chromeWindowControlHoverGroup = nil
        chromeWindowControlButtons.removeAll()

        let buttonSize = CGSize(width: 14, height: 14)
        let yFromTop = chromeControlTopY(layout: layout)
        let buttonY = CGFloat(chrome.height) - yFromTop - buttonSize.height
        let leadingX = chromeControlLeadingX(chrome: chrome, layout: layout)

        let specs: [(NSWindow.ButtonType, CGFloat, Selector, String, String)] = [
            (.closeButton,       leadingX,      #selector(handleChromeCloseButton(_:)), "chrome-close-button", "Close window"),
            (.miniaturizeButton, leadingX + 20, #selector(handleChromeMinimizeButton(_:)), "chrome-minimize-button", "Minimize window"),
            (.zoomButton,        leadingX + 40, #selector(handleChromeZoomButton(_:)), "chrome-zoom-button", "Enter full screen"),
        ]

        for (buttonType, x, action, identifier, label) in specs {
            guard let btn = NSWindow.standardWindowButton(
                buttonType,
                for: [.titled, .closable, .miniaturizable, .resizable]
            ) else { continue }
            btn.frame = CGRect(x: x, y: buttonY, width: buttonSize.width, height: buttonSize.height)
            btn.identifier = NSUserInterfaceItemIdentifier(identifier)
            btn.setAccessibilityIdentifier(identifier)
            btn.setAccessibilityLabel(label)
            btn.toolTip = label
            btn.isEnabled = true
            btn.target = self
            btn.action = action
            contentView.addSubview(btn)
            chromeWindowControlButtons[buttonType] = btn
        }
        chromeWindowControlHoverGroup = ChromeWindowControlHoverGroup(
            contentView: contentView,
            buttons: chromeWindowControlButtons
        )
        updateChromeZoomButtonLabel(isFullScreen: window.styleMask.contains(.fullScreen))
    }

    func updateChromeZoomButtonLabel(isFullScreen: Bool) {
        guard let button = chromeWindowControlButtons[.zoomButton] else { return }
        let label = isFullScreen ? "Exit full screen" : "Enter full screen"
        button.setAccessibilityLabel(label)
        button.toolTip = "\(label) (Option-click to zoom window)"
        chromeWindowControlHoverGroup?.setZoomFullScreen(isFullScreen)
    }

    private static var mercuryControlsDockRect: CGRect {
        CGRect(x: 296, y: 16, width: 98, height: 30)
    }

    private func chromeControlLeadingX(
        chrome: ChromeDescriptor,
        layout: SkinLayoutDescriptor?
    ) -> CGFloat {
        let standardGroupWidth: CGFloat = 54
        if let dock = layout?.windowControlsDock {
            let dockRect = CGRect(x: dock.x, y: dock.y, width: dock.width, height: dock.height)
            return dockRect.midX - standardGroupWidth / 2
        }

        guard let layout,
              layout.islands == nil,
              let channel = layout.channelVessel,
              let seam = layout.seam else {
            return 7
        }

        switch channel.dock {
        case .left:
            // For vessel skins, traffic lights belong visually to the
            // main text body rather than the detachable channel spine.
            // Coordinate space is chrome-image top-left; frame x is
            // unchanged by AppKit's bottom-left y conversion.
            let mainBodyX = CGFloat(chrome.interiorRect.x) + channel.size + seam.thickness
            if layout.screenVessel?.variant == .mercuryScreenBody {
                return Self.mercuryControlsDockRect.midX - standardGroupWidth / 2
            }
            return mainBodyX + 18
        case .unsupported:
            return 7
        }
    }

    private func chromeControlTopY(layout: SkinLayoutDescriptor?) -> CGFloat {
        let buttonSize: CGFloat = 14
        if let dock = layout?.windowControlsDock {
            let dockRect = CGRect(x: dock.x, y: dock.y, width: dock.width, height: dock.height)
            return dockRect.midY - buttonSize / 2
        }
        if layout?.islands == nil, layout?.screenVessel?.variant == .mercuryScreenBody {
            return Self.mercuryControlsDockRect.midY - buttonSize / 2
        }
        return 6
    }

    /// Install invisible drag handles over non-content chrome. This
    /// keeps the terminal and tab/sidebar controls interactive while
    /// giving borderless chrome windows a predictable title-shelf grab
    /// target.
    func installChromeDragHandles(
        in contentView: NSView,
        chrome: ChromeDescriptor,
        layout: SkinLayoutDescriptor?
    ) {
        tearDownChromeDragHandles()

        let chromeWidth = CGFloat(chrome.width)
        let chromeHeight = CGFloat(chrome.height)
        let interiorTop = CGFloat(chrome.interiorRect.y)
        let topShelfHeight = min(max(interiorTop, 32), 52)
        guard topShelfHeight > 0 else { return }

        let topLeftRects: [CGRect]
        if let configuredRects = layout?.dragRects, !configuredRects.isEmpty {
            topLeftRects = configuredRects.map {
                CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
            }
        } else if let layout,
                  layout.islands == nil,
                  let channel = layout.channelVessel,
                  let seam = layout.seam,
                  channel.dock == .left,
                  layout.screenVessel?.variant == .mercuryScreenBody {
            topLeftRects = mercuryDeckDragHandleRects(
                chrome: chrome,
                channel: channel,
                seam: seam
            )
        } else if let layout,
                  layout.islands == nil,
                  let channel = layout.channelVessel,
                  let seam = layout.seam,
                  channel.dock == .left {
            let mainBodyX = CGFloat(chrome.interiorRect.x) + channel.size + seam.thickness
            let trailingInset = max(0, chromeWidth - CGFloat(chrome.interiorRect.x + chrome.interiorRect.width))
            var rects = [CGRect(
                x: mainBodyX,
                y: 0,
                width: max(0, chromeWidth - mainBodyX - trailingInset),
                height: topShelfHeight
            )]
            if channel.variant == .mercuryControlSpine {
                // The side spine reads as a second small window. Give
                // its exposed top cap a grab strip without covering the
                // launcher below it.
                rects.append(CGRect(x: 4, y: 58, width: channel.size - 6, height: 18))
            }
            topLeftRects = rects
        } else {
            topLeftRects = [CGRect(x: 0, y: 0, width: chromeWidth, height: topShelfHeight)]
        }

        chromeDragOverlays = topLeftRects.compactMap {
            installChromeDragOverlay(in: contentView, topLeftRect: $0, chromeHeight: chromeHeight)
        }
        (contentView as? ShapedContentView)?.chromeDragRegions = chromeDragOverlays.map(\.frame)
    }

    private func mercuryDeckDragHandleRects(
        chrome: ChromeDescriptor,
        channel: ChannelVesselLayoutDescriptor,
        seam: SeamLayoutDescriptor
    ) -> [CGRect] {
        let chromeWidth = CGFloat(chrome.width)
        let mainBodyX = CGFloat(chrome.interiorRect.x) + channel.size + seam.thickness
        let mainBodyWidth = max(0, chromeWidth - mainBodyX - 6)

        return [
            // The visible top metal shelf.
            CGRect(x: mainBodyX, y: 8, width: mainBodyWidth, height: 70),
            // Left, right, and bottom frame rails around the console.
            CGRect(x: mainBodyX, y: 78, width: 18, height: 594),
            CGRect(x: chromeWidth - 26, y: 78, width: 20, height: 594),
            CGRect(x: mainBodyX, y: 672, width: mainBodyWidth, height: 20),
            // The side panel's exposed top cap, aligned from the same
            // vertical offset the skin declares for the channel vessel.
            CGRect(
                x: 4,
                y: 58,
                width: max(0, channel.size - 6),
                height: max(18, min(40, (channel.capStart - (channel.verticalOffset ?? 0)) / 2))
            ),
        ]
    }

    private func installChromeDragOverlay(
        in contentView: NSView,
        topLeftRect rect: CGRect,
        chromeHeight: CGFloat
    ) -> WindowDragOverlay? {
        guard rect.width > 0, rect.height > 0 else { return nil }
        let overlay = WindowDragOverlay(frame: frameFromTopLeftRect(rect, chromeHeight: chromeHeight))
        overlay.autoresizingMask = []
        overlay.toolTip = "Drag Holoscape window"
        overlay.setAccessibilityElement(false)
        contentView.addSubview(overlay, positioned: .above, relativeTo: currentChromeInteriorView)
        return overlay
    }

    func tearDownChromeDragHandles() {
        for overlay in chromeDragOverlays {
            overlay.removeFromSuperview()
        }
        chromeDragOverlays.removeAll()
        if let shapedContent = window.contentView as? ShapedContentView {
            shapedContent.chromeDragRegions = []
            shapedContent.chromeDragExclusionRegions = []
        }
    }

    private func updateChromeDragExclusions(in contentView: NSView) {
        guard let shapedContent = contentView as? ShapedContentView else { return }
        shapedContent.chromeDragExclusionRegions = chromeWindowControlButtons.values.map {
            $0.frame.insetBy(dx: -6, dy: -6)
        }
    }

    private func frameFromTopLeftRect(_ rect: CGRect, chromeHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.minX,
            y: chromeHeight - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    @objc private func handleChromeCloseButton(_ sender: Any?) {
        guard window.styleMask.contains(.closable) else { return }
        if let shouldClose = window.delegate?.windowShouldClose?(window), !shouldClose {
            return
        }
        window.close()
    }

    @objc private func handleChromeMinimizeButton(_ sender: Any?) {
        guard window.styleMask.contains(.miniaturizable) else { return }
        window.miniaturize(sender)
    }

    @objc private func handleChromeZoomButton(_ sender: Any?) {
        let optionPressed = NSApp.currentEvent?.modifierFlags.contains(.option) ?? false
        if optionPressed {
            window.performZoom(sender)
            return
        }
        window.toggleFullScreen(sender)
    }

    /// Install a mask on the content view's layer so
    /// AppKit actually clips the window backing to the chrome
    /// silhouette. PNG alpha on `ChromeHostView` is both the visual
    /// content and the source for this mask. Without it, cut corners
    /// and inter-window gaps render opaque charcoal regardless of PNG
    /// alpha. Canonical recipe — see
    /// `docs/research/chrome-transparency-root-cause.md`.
    func installChromeSilhouetteMask(
        on contentView: NSView,
        size: NSSize,
        baseImage: CGImage? = nil,
        cornerRadius: CGFloat
    ) {
        contentView.wantsLayer = true
        // AppKit creates the backing layer lazily on the first draw.
        // We're still on the same call stack as makeKeyAndOrderFront —
        // the run loop hasn't done a display pass yet — so layer can be
        // nil here and `layer?.mask = mask` would silently no-op.
        // Explicitly assign a backing layer to force immediate creation.
        if contentView.layer == nil {
            let backingLayer = CALayer()
            backingLayer.frame = CGRect(origin: .zero, size: size)
            backingLayer.backgroundColor = NSColor.clear.cgColor
            backingLayer.isOpaque = false
            contentView.layer = backingLayer
        }
        guard let layer = contentView.layer else {
            NSLog("[chrome] installChromeSilhouetteMask: layer nil after explicit assignment — mask not installed")
            return
        }
        layer.backgroundColor = NSColor.clear.cgColor
        layer.isOpaque = false

        let rect = CGRect(origin: .zero, size: size)
        let mask = CALayer()
        mask.frame = rect
        if let baseImage {
            let sampler = AlphaHitSampler(baseImage: baseImage, logicalSize: size)
            (contentView as? ShapedContentView)?.alphaSampler = sampler
            mask.contents = sampler?.makeWindowMaskImage() ?? baseImage
            mask.contentsGravity = .resize
            mask.contentsScale = max(1, CGFloat(baseImage.width) / max(size.width, 1))
        } else {
            (contentView as? ShapedContentView)?.alphaSampler = nil
            let path = CGPath(
                roundedRect: rect,
                cornerWidth: cornerRadius,
                cornerHeight: cornerRadius,
                transform: nil
            )
            let shapeMask = CAShapeLayer()
            shapeMask.frame = rect
            shapeMask.path = path
            shapeMask.fillColor = NSColor.white.cgColor
            shapeMask.fillRule = .nonZero
            layer.mask = shapeMask
            return
        }
        layer.mask = mask
    }

    // MARK: - Reconstruction

    /// Construct a fresh `ShapedBorderlessWindow` born borderless +
    /// transparent + shadow-free, migrate the main window's state
    /// into it, and replace `self.window`.
    ///
    /// Required per Requirement 3.1 — AppKit locks in opaque window
    /// backing at construction time
    /// (`docs/research/chrome-risk1-transparency-findings.md`), so
    /// transparency cannot be achieved by property-flipping the
    /// existing titled window. The isolation test from PR #1 proved
    /// the recipe works on a fresh borderless window; this method is
    /// that recipe.
    ///
    /// State migration: delegate, child windows (Reader Mode panel,
    /// BugReportDialog), first responder (when it's a view in the
    /// content tree). The old window is `orderOut`'d with a nil
    /// delegate — avoids spurious `windowWillClose` callbacks on the
    /// controller. ARC collects the old window.
    @discardableResult
    func reconstructAsBorderlessTransparent(size: NSSize) -> ShapedBorderlessWindow {
        let oldWindow = window

        // New borderless window with the Cocoa Transparency Recipe
        // applied AT CONSTRUCTION TIME (the load-bearing invariant).
        let newWindow = ShapedBorderlessWindow(
            contentRect: NSRect(origin: oldWindow.frame.origin, size: size),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        newWindow.isReleasedWhenClosed = false
        newWindow.isOpaque = false
        newWindow.backgroundColor = .clear
        // hasShadow = true is canonical — every reference shaped-window
        // implementation uses it. AppKit computes the shadow from the
        // composited content-view alpha, so the shadow respects the
        // CAShapeLayer mask installed in `applyChromeSkin`.
        newWindow.hasShadow = true
        newWindow.title = oldWindow.title
        newWindow.titleVisibility = .hidden
        newWindow.titlebarAppearsTransparent = true
        newWindow.collectionBehavior = oldWindow.collectionBehavior.union([.fullScreenPrimary])
        newWindow.contentMinSize = size
        newWindow.contentMaxSize = size

        // Install a fresh `ShapedContentView` root so click-through
        // + drag region hooks (`HitRegionSampler`, `DragRegionTracker`)
        // continue to find the expected view class.
        let freshContent = ShapedContentView(frame: NSRect(origin: .zero, size: size))
        // Use a layer-hosting pattern: assign the backing layer before
        // wantsLayer=true so the layer is never nil. Set the layer frame
        // explicitly because AppKit does not auto-sync layer-hosting frames.
        let freshLayer = CALayer()
        freshLayer.frame = CGRect(origin: .zero, size: size)
        freshLayer.backgroundColor = NSColor.clear.cgColor
        freshLayer.isOpaque = false
        freshContent.layer = freshLayer
        freshContent.wantsLayer = true
        newWindow.contentView = freshContent
        animationEngine.hostView = freshContent

        completeWindowReconstruction(newWindow, replacing: oldWindow)
        return newWindow
    }

    /// Reverse `applyChromeSkin`: reconstruct the window as a regular
    /// titled window and reattach the stable app host directly under
    /// the titled content root.
    func teardownChromeSkin() {
        guard window is ShapedBorderlessWindow else { return }

        let previousResponder = window.firstResponder
        teardownActiveChromeOverlays()

        let newWindow = reconstructAsTitled(size: window.frame.size)
        guard let contentView = newWindow.contentView else {
            NSLog("MainWindowController: teardownChromeSkin — contentView nil after reconstruction; app subviews orphaned")
            assertionFailure("reconstructAsTitled must produce a non-nil contentView")
            return
        }

        attachAppContentHost(to: contentView)
        contentView.layoutSubtreeIfNeeded()

        // Disable background-drag (chrome mode sets this; it's wrong
        // for the regular titled window which has a real title bar).
        newWindow.isMovableByWindowBackground = false

        if let responder = previousResponder as? NSView,
           responder.window === newWindow {
            newWindow.makeFirstResponder(responder)
        }

        DispatchQueue.main.async { [weak self] in
            self?.updateTabBarLeading()
        }
    }

    /// Tear down all active chrome overlays, animation renderers, traffic
    /// lights, drag handles, and pre-v4 shape trackers on the outgoing window
    /// before constructing its replacement.
    private func teardownActiveChromeOverlays(restoreStandardLayout: Bool = true) {
        chromeWindowControlHoverGroup?.invalidate()
        chromeWindowControlHoverGroup = nil
        chromeWindowControlButtons.removeAll()
        tearDownChromeDragHandles()
        teardownFreeformIslands(restoreStandardLayout: restoreStandardLayout)
        currentChromeHostView?.setDensityMode(.off)
        chromeAnimationClock.stop()
        acceptedChromeAnimations.removeAll()
        currentChromeHostView?.removeFromSuperview()
        currentChromeHostView = nil
        currentChromeInteriorView?.removeFromSuperview()
        currentChromeInteriorView = nil
        tearDownOldCAMaskPath(on: window)
        clearPreV4ShapeState()
    }

    func reconstructAsTitled(size: NSSize) -> NSWindow {
        let oldWindow = window
        let minimumSize = Self.minimumWindowContentSize
        let contentSize = NSSize(
            width: max(size.width, minimumSize.width),
            height: max(size.height, minimumSize.height)
        )

        let newWindow = NSWindow(
            contentRect: NSRect(origin: oldWindow.frame.origin, size: contentSize),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        newWindow.isReleasedWhenClosed = false
        newWindow.contentMinSize = Self.minimumWindowContentSize
        newWindow.isOpaque = true
        newWindow.backgroundColor = .windowBackgroundColor
        newWindow.title = oldWindow.title
        newWindow.titleVisibility = .hidden
        newWindow.titlebarAppearsTransparent = true
        newWindow.collectionBehavior = oldWindow.collectionBehavior.union([.fullScreenPrimary])

        let freshContent = ShapedContentView(frame: NSRect(origin: .zero, size: contentSize))
        freshContent.wantsLayer = true
        newWindow.contentView = freshContent
        newWindow.setFrame(
            newWindow.constrainFrameRect(newWindow.frame, to: oldWindow.screen),
            display: false
        )
        animationEngine.hostView = freshContent

        completeWindowReconstruction(newWindow, replacing: oldWindow)
        return newWindow
    }

    private func completeWindowReconstruction(_ newWindow: NSWindow, replacing oldWindow: NSWindow) {
        let wasKey = oldWindow.isKeyWindow
        newWindow.alphaValue = oldWindow.alphaValue
        oldWindow.animationBehavior = .none
        newWindow.animationBehavior = .none

        for child in oldWindow.childWindows ?? [] {
            oldWindow.removeChildWindow(child)
            newWindow.addChildWindow(child, ordered: .above)
        }

        oldWindow.delegate = nil
        newWindow.delegate = self

        // Bring the new window online BEFORE ordering the old one out so the
        // app does not deactivate across the window swap.
        if wasKey {
            newWindow.makeKeyAndOrderFront(nil)
        } else {
            newWindow.orderFront(nil)
        }
        oldWindow.orderOut(nil)

        // First-responder restoration is the caller's job once subviews attach.
        newWindow.makeFirstResponder(nil)
        self.window = newWindow
    }

    // MARK: - Installation helpers

    /// Install `ChromeHostView` as a subview of the content view.
    /// The host paints the static Base_Layer; animated layers land
    /// in its `animatedLayersContainer`.
    @discardableResult
    func installChromeHostView(
        chrome: ChromeDescriptor,
        baseImage: CGImage,
        animationImages: [String: NSImage] = [:],
        in container: NSView
    ) -> ChromeHostView {
        let host = ChromeHostView(
            chrome: chrome,
            baseImage: baseImage,
            clock: chromeAnimationClock,
            animationImages: animationImages
        )
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host, positioned: .below, relativeTo: nil)
        currentChromeHostView = host
        return host
    }

    /// Install only animation descriptors accepted by the load-time
    /// validator. Invalid descriptors are retained neither in
    /// `acceptedChromeAnimations` nor in `ChromeHostView`, so density mode
    /// transitions never resurrect rejected layers.
    func installValidatedChromeAnimations(from loaded: LoadedSkin, into host: ChromeHostView) {
        chromeDensityMode = densityModeManager.mode
        guard let animations = loaded.chrome?.animations, !animations.isEmpty else {
            acceptedChromeAnimations = []
            chromeAnimationClock.stop()
            return
        }
        let disabled = loaded.chromeValidation?.disabledAnimationIDs ?? []
        let accepted = animations.filter { !disabled.contains($0.id) }
        acceptedChromeAnimations = accepted
        guard !accepted.isEmpty else {
            chromeAnimationClock.stop()
            return
        }
        reconcileChromeAnimationState()
    }

    /// Install `ChromeDebugOverlay` into `ChromeHostView` when
    /// `HOLOSCAPE_PNG_CHROME_DEBUG=1` (or `forceEnable == true` in tests).
    @discardableResult
    func installChromeDebugOverlayIfEnabled(
        chrome: ChromeDescriptor,
        baseImage: CGImage,
        windowShape: WindowShapeDescriptor?,
        into hostView: ChromeHostView,
        forceEnable: Bool = false
    ) -> ChromeDebugOverlay? {
        guard forceEnable || ChromeDebugOverlay.isEnabled else { return nil }
        let overlay = ChromeDebugOverlay(
            frame: hostView.bounds,
            chrome: chrome,
            baseImage: baseImage,
            windowShape: windowShape,
            renderers: hostView.renderers
        )
        overlay.autoresizingMask = [.width, .height]
        hostView.addSubview(overlay)
        return overlay
    }

    /// Install `InteriorView` pinned to `chrome.interiorRect`.
    /// App-content subviews reparent into this view.
    @discardableResult
    func installInteriorView(
        interiorRect: SkinRect,
        interiorPath: [Polygon]?,
        in container: NSView
    ) -> InteriorView {
        let interior = InteriorView(rect: interiorRect, interiorPath: interiorPath)
        let frame = InteriorView.computedFrame(
            interiorRect: interiorRect,
            in: container.bounds,
            superviewIsFlipped: container.isFlipped
        )
        interior.frame = frame
        // Top-left origin — match ChromeHostView's coord convention.
        container.addSubview(interior, positioned: .above, relativeTo: nil)
        interior.needsLayout = true
        currentChromeInteriorView = interior
        return interior
    }

    /// Remove any CA-mask state left on the content view. A newly-
    /// constructed window's content view has no mask; this is a
    /// safety net for future reconstructions that might start from
    /// an already-masked state.
    func tearDownOldCAMaskPath(on targetWindow: NSWindow) {
        guard let contentView = targetWindow.contentView else { return }
        contentView.layer?.mask = nil
        (contentView as? ShapedContentView)?.sampler = nil
        (contentView as? ShapedContentView)?.alphaSampler = nil
    }

    // MARK: - Accessibility hooks

    /// Density mode change notification target. Updates `chromeDensityMode`
    /// and reconciles animated layers against both density mode and Reduce Motion.
    func updateDensityModeOnChrome(_ mode: DensityModeManager.Mode) {
        chromeDensityMode = mode
        reconcileChromeAnimationState()
    }

    /// Accessibility Reduce Motion change hook. Reconciles animated layers
    /// against both Reduce Motion and the active density mode so unrelated
    /// display changes never unpause `.minimal` or reactivate `.off`.
    func handleReduceMotionChange() {
        reconcileChromeAnimationState()
    }

    /// Reconciles `currentChromeHostView` renderers and `chromeAnimationClock`
    /// with `chromeDensityMode` and `isReduceMotionEnabled()`, restoring from
    /// validated `acceptedChromeAnimations` whenever layers were torn down.
    func reconcileChromeAnimationState() {
        guard let host = currentChromeHostView else {
            chromeAnimationClock.stop()
            return
        }
        switch chromeDensityMode {
        case .off:
            host.setDensityMode(.off)
        case .minimal:
            if host.renderers.isEmpty, !acceptedChromeAnimations.isEmpty {
                host.installAnimatedLayers(acceptedChromeAnimations)
            }
            host.setDensityMode(.minimal)
            if isReduceMotionEnabled() {
                host.freezeForReduceMotion()
            }
        case .full:
            guard !acceptedChromeAnimations.isEmpty else {
                chromeAnimationClock.stop()
                return
            }
            if host.renderers.isEmpty {
                host.installAnimatedLayers(acceptedChromeAnimations)
            }
            if isReduceMotionEnabled() {
                host.freezeForReduceMotion()
            } else {
                host.setDensityMode(.full)
            }
        }
    }
}

@MainActor
final class ChromeWindowControlHoverGroup: NSObject {
    private weak var contentView: NSView?
    private var trackingArea: NSTrackingArea?
    private let groupRect: CGRect
    let overlays: [NSView]

    init(contentView: NSView, buttons: [NSWindow.ButtonType: NSButton]) {
        self.contentView = contentView
        self.groupRect = buttons.values
            .map(\.frame)
            .reduce(CGRect.null) { $0.union($1) }
            .insetBy(dx: -5, dy: -5)
        self.overlays = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { type in
            guard let button = buttons[type] else { return nil }
            let overlay = ChromeWindowControlGlyphView(buttonType: type, frame: button.frame)
            contentView.addSubview(overlay, positioned: .above, relativeTo: button)
            return overlay
        }
        super.init()

        if !groupRect.isNull {
            let area = NSTrackingArea(
                rect: groupRect,
                options: [.mouseEnteredAndExited, .activeAlways],
                owner: self,
                userInfo: nil
            )
            contentView.addTrackingArea(area)
            trackingArea = area
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationDidBecomeActive(_:)),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationDidResignActive(_:)),
            name: NSApplication.didResignActiveNotification,
            object: nil
        )
        reconcileHoverStateFromPointer()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func invalidate() {
        if let trackingArea {
            contentView?.removeTrackingArea(trackingArea)
            self.trackingArea = nil
        }
        overlays.forEach { $0.removeFromSuperview() }
    }

    @objc(mouseEntered:)
    func mouseEntered(_ event: NSEvent) {
        reconcileHoverState(pointerInside: true, applicationIsActive: NSApp.isActive)
    }

    @objc(mouseExited:)
    func mouseExited(_ event: NSEvent) {
        reconcileHoverState(pointerInside: false, applicationIsActive: NSApp.isActive)
    }

    func reconcileHoverState(pointerInside: Bool, applicationIsActive: Bool) {
        setHovered(pointerInside && applicationIsActive)
    }

    func setHovered(_ hovered: Bool) {
        overlays.forEach { $0.isHidden = !hovered }
    }

    func setZoomFullScreen(_ isFullScreen: Bool) {
        overlays
            .compactMap { $0 as? ChromeWindowControlGlyphView }
            .first { $0.buttonType == .zoomButton }?
            .isFullScreen = isFullScreen
    }

    var zoomGlyphIsFullScreen: Bool {
        overlays
            .compactMap { $0 as? ChromeWindowControlGlyphView }
            .first { $0.buttonType == .zoomButton }?
            .isFullScreen ?? false
    }

    @objc private func applicationDidBecomeActive(_ notification: Notification) {
        reconcileHoverStateFromPointer()
    }

    @objc private func applicationDidResignActive(_ notification: Notification) {
        reconcileHoverState(pointerInside: false, applicationIsActive: false)
    }

    private func reconcileHoverStateFromPointer() {
        guard let contentView, let window = contentView.window, !groupRect.isNull else {
            setHovered(false)
            return
        }
        let localPoint = contentView.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        reconcileHoverState(
            pointerInside: groupRect.contains(localPoint),
            applicationIsActive: NSApp.isActive
        )
    }
}

@MainActor
private final class ChromeWindowControlGlyphView: NSView {
    let buttonType: NSWindow.ButtonType
    var isFullScreen = false {
        didSet {
            if oldValue != isFullScreen { needsDisplay = true }
        }
    }

    init(buttonType: NSWindow.ButtonType, frame: CGRect) {
        self.buttonType = buttonType
        super.init(frame: frame)
        isHidden = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let path = NSBezierPath()
        path.lineWidth = 1.15
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        NSColor(calibratedWhite: 0.12, alpha: 0.72).setStroke()

        switch buttonType {
        case .closeButton:
            path.move(to: NSPoint(x: 4.5, y: 4.5))
            path.line(to: NSPoint(x: 9.5, y: 9.5))
            path.move(to: NSPoint(x: 9.5, y: 4.5))
            path.line(to: NSPoint(x: 4.5, y: 9.5))
        case .miniaturizeButton:
            path.move(to: NSPoint(x: 4, y: 7))
            path.line(to: NSPoint(x: 10, y: 7))
        case .zoomButton:
            if isFullScreen {
                path.move(to: NSPoint(x: 4.5, y: 5.5))
                path.line(to: NSPoint(x: 7.5, y: 5.5))
                path.line(to: NSPoint(x: 7.5, y: 8.5))
                path.move(to: NSPoint(x: 9.5, y: 8.5))
                path.line(to: NSPoint(x: 6.5, y: 8.5))
                path.line(to: NSPoint(x: 6.5, y: 5.5))
            } else {
                path.move(to: NSPoint(x: 4.5, y: 8.5))
                path.line(to: NSPoint(x: 4.5, y: 5.5))
                path.line(to: NSPoint(x: 7.5, y: 5.5))
                path.move(to: NSPoint(x: 9.5, y: 5.5))
                path.line(to: NSPoint(x: 9.5, y: 8.5))
                path.line(to: NSPoint(x: 6.5, y: 8.5))
            }
        default:
            return
        }
        path.stroke()
    }
}
