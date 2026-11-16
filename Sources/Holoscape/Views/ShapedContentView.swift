import AppKit

/// Content view for a shaped window. Overrides `hitTest(_:)` so
/// points outside the declared polygon region pass through to
/// whatever is behind Holoscape (Amplify Requirement 3.1).
///
/// Without this override, AppKit's default hit testing treats the
/// entire (borderless) window as clickable — the mask makes those
/// regions invisible, but mouse events still land inside the window
/// instead of reaching the app beneath. Returning `nil` from
/// `hitTest(_:)` signals "this point isn't my problem, try the
/// window server's next hit test target," which produces native
/// click-through behavior.
///
/// `sampler` is the injected polygon-or-whatever oracle. When nil,
/// the override short-circuits to `super.hitTest(_:)` — default
/// rectangular behavior. Nil is the legitimate state between
/// reconstruction-to-shaped and the sampler injection that follows
/// in `MainWindowController.applyWindowShape`.
/// Invisible drag strip installed on top of every other subview in a
/// shaped window. `isMovableByWindowBackground = true` is useless in
/// Holoscape because the content view is fully populated with chrome
/// subviews (tab bar, sidebar, terminal) — there is no bare "window
/// background" pixel for AppKit to latch drag onto. This overlay
/// hands a dedicated strip of pixels the sole job of moving the
/// window, Winamp-title-bar-style.
///
/// No fill, no sampler, no interaction beyond performDrag. Installed
/// and torn down by `MainWindowController.applyDragRegions` when a
/// shape is active and the skin declares no explicit drag regions
/// (Req 4.6 fallback — whole-window drag).
final class WindowDragOverlay: NSView {
    override func mouseDown(with event: NSEvent) {
        // `performDrag` drives the native window-move gesture; no
        // need to compute deltas or do anything per-frame. It blocks
        // until the user releases the mouse.
        window?.performDrag(with: event)
    }

    override var mouseDownCanMoveWindow: Bool { true }

    // Let clicks outside the overlay fall straight through to the
    // subviews beneath. The overlay's job is ONLY to own mouseDown
    // within its own frame — not to block anything outside it.
    // `self` rather than `super.hitTest(point)` inside the bounds is
    // intentional: the overlay has no descendants, so super would
    // always return the overlay anyway, and short-circuiting avoids
    // the traversal. If a descendant is ever added, switch to
    // `super.hitTest(point)` so the click routes to it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if bounds.contains(point) { return self }
        return nil
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .openHand)
    }
}

/// Per-pixel alpha hit-region sampler for v4 baked-chrome windows.
///
/// Extracts an 8-bit alpha map from `baseImage` once at skin load and maps
/// AppKit bottom-left view coordinates into top-left bitmap coordinates in O(1).
/// Points with `alpha < alphaThreshold` return `false` so
/// `ShapedContentView.hitTest(_:)` returns `nil`, allowing transparent cutouts
/// and inter-vessel separation gaps to click through to windows behind Holoscape.
struct AlphaHitSampler: Sendable {
    /// Single shared alpha floor (`16/255`) distinguishing visible/clickable
    /// window pixels from transparent click-through voids. Both hit testing
    /// and window mask generation call `isWindowPixel(alpha:threshold:)`.
    static let windowAlphaThreshold: UInt8 = 16

    let pixelWidth: Int
    let pixelHeight: Int
    let logicalSize: CGSize
    let alphaBytes: [UInt8]
    let alphaThreshold: UInt8

    static func isWindowPixel(alpha: UInt8, threshold: UInt8 = windowAlphaThreshold) -> Bool {
        alpha >= threshold
    }

    init?(baseImage: CGImage, logicalSize: CGSize, alphaThreshold: UInt8 = AlphaHitSampler.windowAlphaThreshold) {
        let width = baseImage.width
        let height = baseImage.height
        guard width > 0, height > 0,
              logicalSize.width > 0, logicalSize.height > 0 else {
            return nil
        }

        let bytesPerRow = width * 4
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.draw(baseImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let dataPtr = context.data else {
            return nil
        }
        let rgba = dataPtr.assumingMemoryBound(to: UInt8.self)
        var extracted = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let srcRow = y * bytesPerRow
            let dstRow = y * width
            for x in 0..<width {
                extracted[dstRow + x] = rgba[srcRow + x * 4 + 3]
            }
        }

        self.pixelWidth = width
        self.pixelHeight = height
        self.logicalSize = logicalSize
        self.alphaBytes = extracted
        self.alphaThreshold = alphaThreshold
    }

    func contains(_ point: NSPoint) -> Bool {
        guard point.x >= 0, point.y >= 0,
              point.x < logicalSize.width, point.y < logicalSize.height else {
            return false
        }
        let normalizedX = point.x / logicalSize.width
        let normalizedTopY = (logicalSize.height - point.y) / logicalSize.height
        let px = min(max(Int(normalizedX * CGFloat(pixelWidth)), 0), pixelWidth - 1)
        let py = min(max(Int(normalizedTopY * CGFloat(pixelHeight)), 0), pixelHeight - 1)
        return Self.isWindowPixel(alpha: alphaBytes[py * pixelWidth + px], threshold: alphaThreshold)
    }

    /// Build a binary (`255` vs `0` alpha) window mask image using the exact
    /// same `isWindowPixel` rule as `contains(_:)`, so translucent chrome pixels
    /// (`alpha >= 16`) preserve full opacity on child app content while voids
    /// stay invisible and click-through. When `croppingTo` is supplied in
    /// top-left base-image pixel coordinates, only that sub-rect is allocated
    /// and converted.
    func makeWindowMaskImage(croppingTo pixelRect: CGRect? = nil) -> CGImage? {
        let fullBounds = CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight)
        let cropRect = pixelRect.map { $0.integral.intersection(fullBounds) } ?? fullBounds
        let cropWidth = Int(cropRect.width)
        let cropHeight = Int(cropRect.height)
        guard cropWidth > 0, cropHeight > 0 else { return nil }

        let minX = Int(cropRect.minX)
        let minY = Int(cropRect.minY)
        let bytesPerRow = cropWidth * 4
        var maskData = Data(count: bytesPerRow * cropHeight)
        maskData.withUnsafeMutableBytes { rawBuffer in
            guard let pixels = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt32.self) else { return }
            for dy in 0..<cropHeight {
                let srcRow = (minY + dy) * pixelWidth + minX
                let dstRow = dy * cropWidth
                for dx in 0..<cropWidth {
                    pixels[dstRow + dx] = Self.isWindowPixel(
                        alpha: alphaBytes[srcRow + dx],
                        threshold: alphaThreshold
                    ) ? UInt32.max : 0
                }
            }
        }
        guard let provider = CGDataProvider(data: maskData as CFData) else {
            return nil
        }
        return CGImage(
            width: cropWidth,
            height: cropHeight,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }
}

final class ShapedContentView: NSView {
    /// Chrome-mode drag regions in this view's bottom-left coordinate
    /// space. These are installed by `MainWindowController` for baked
    /// chrome skins. They intentionally live at the root hit-test layer
    /// instead of relying only on transparent overlay subviews; AppKit
    /// hit-testing through fully-populated borderless windows is too
    /// easy to break with child views.
    var chromeDragRegions: [CGRect] = [] {
        didSet { window?.invalidateCursorRects(for: self) }
    }

    /// Rects that must stay interactive even when visually inside a
    /// drag region, e.g. detached traffic-light buttons.
    var chromeDragExclusionRegions: [CGRect] = [] {
        didSet { window?.invalidateCursorRects(for: self) }
    }

    /// The hit-region oracle driving click-through decisions.
    /// MainWindowController sets this after reconstruction; swapping
    /// in a new sampler is how per-skin shape changes take effect
    /// without rebuilding the view.
    var sampler: HitRegionSampler?

    /// Per-pixel alpha hit-region oracle for v4 baked-chrome windows.
    /// Installed by `MainWindowController.installChromeSilhouetteMask`
    /// when a `baseImage` is present and cleared on teardown.
    var alphaSampler: AlphaHitSampler?

    /// Amplify Task 9 — injected by `MainWindowController.applyWindowShape`
    /// when the manifest declares drag regions. Nil means no drag
    /// routing; mouseDown goes to super, cursorUpdate uses the system
    /// default. Installing a new tracker on skin switch is the
    /// controller's responsibility — this view just reads it.
    var dragRegionTracker: DragRegionTracker?

    /// True while the mouse button is held down inside the view. Used
    /// by `cursorUpdate` to pick between `.openHand` (hover) and
    /// `.closedHand` (hover + drag in flight).
    private var isMouseDown: Bool = false

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Content-view coordinates on a borderless + fullSizeContentView
        // window match window-content coordinates 1:1, which is what
        // the sampler's polygons are authored against. No coordinate
        // conversion needed.
        if let sampler = sampler, !sampler.contains(point) {
            return nil
        }
        if let alphaSampler = alphaSampler, !alphaSampler.contains(point) {
            return nil
        }
        if canStartChromeDrag(at: point) {
            return self
        }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        // Set isMouseDown unconditionally — not just on the tracker-
        // consumed branch. Otherwise a mouseDown that falls outside
        // every drag region would leave `isMouseDown == false`, and
        // if the cursor subsequently enters a region while the button
        // is still held, `cursorUpdate` would show the openHand glyph
        // instead of closedHand. State machine needs to reflect the
        // ACTUAL button state, not the consumed-by-tracker state.
        isMouseDown = true
        let point = convert(event.locationInWindow, from: nil)
        if canStartChromeDrag(at: point) {
            window?.performDrag(with: event)
            return
        }
        if let tracker = dragRegionTracker, tracker.handleMouseDown(event) {
            // Tracker consumed the event — it invoked performDrag.
            // We must NOT forward to super (which would deliver a
            // spurious click into whatever view is underneath).
            return
        }
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        isMouseDown = false
        super.mouseUp(with: event)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        // Register the arrow cursor for the entire content view as the
        // baseline. Without this, moving off a subview that set the
        // I-beam (e.g., the terminal) leaves the cursor as I-beam
        // indefinitely — AppKit only restores it if there's a cursor
        // rect to restore to. Subviews override this for their own
        // regions via their own resetCursorRects.
        addCursorRect(bounds, cursor: .arrow)
        for region in chromeDragRegions {
            addCursorRect(region, cursor: .openHand)
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if canStartChromeDrag(at: point) {
            (isMouseDown ? NSCursor.closedHand : NSCursor.openHand).set()
            return
        }
        if let tracker = dragRegionTracker {
            if let cursor = tracker.cursorForPoint(point, mouseDown: isMouseDown) {
                cursor.set()
                return
            }
        }
        super.cursorUpdate(with: event)
    }

    private func canStartChromeDrag(at point: NSPoint) -> Bool {
        guard chromeDragRegions.contains(where: { $0.contains(point) }) else {
            return false
        }
        return !chromeDragExclusionRegions.contains { $0.contains(point) }
    }
}
