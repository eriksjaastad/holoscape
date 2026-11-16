import AppKit

/// Freeform container for one app-content island (`channels`, `screen`,
/// `composer`, or `tabs`) inside a v4 chrome window's `InteriorView`.
///
/// Positioned using `descriptor.rect` translated from chrome top-left coords
/// into `InteriorView`-local space, clipped to `descriptor.path` (even-odd
/// polygons) or `descriptor.corner`, and exposing a transparent `contentView`
/// inset by `descriptor.padding`.
@MainActor
final class FreeformIslandView: NSView {
    let role: String
    let descriptor: IslandDescriptor
    let contentView = NSView()
    private var shapeMaskLayer: CAShapeLayer?
    private var localHitClipPath: CGPath?
    private var backdropBlurView: NSVisualEffectView?
    private var lastClippedSize: CGSize?
    private var lastBackdropMaskSize: CGSize?
    private let windowAlphaSampler: AlphaHitSampler?

    init(role: String, descriptor: IslandDescriptor, alphaSampler: AlphaHitSampler? = nil) {
        self.role = role
        self.descriptor = descriptor
        self.windowAlphaSampler = alphaSampler
        super.init(frame: NSRect(x: 0, y: 0, width: descriptor.rect.width, height: descriptor.rect.height))

        identifier = NSUserInterfaceItemIdentifier("freeform-island-\(role)")
        translatesAutoresizingMaskIntoConstraints = true
        autoresizingMask = []
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.isOpaque = false
        layer?.masksToBounds = true
        setAccessibilityElement(false)
        setAccessibilityRole(.group)

        configureBackdropIfRequested()
        setupContentView()
        applyShapeClip()
    }

    required init?(coder: NSCoder) {
        fatalError("FreeformIslandView does not support NSCoder initialization")
    }

    override var isFlipped: Bool { true }

    /// Compute the island's frame in `InteriorView`-local top-left coordinates.
    static func frameInInterior(islandRect: SkinRect, interiorRect: SkinRect) -> NSRect {
        NSRect(
            x: islandRect.x - interiorRect.x,
            y: islandRect.y - interiorRect.y,
            width: islandRect.width,
            height: islandRect.height
        )
    }

    /// Build the local clip `CGPath` for either polygon `path` (replaces rounded
    /// rect) or rounded-rect `corner`, or `nil` for a plain sharp rectangle.
    static func buildLocalClipPath(for descriptor: IslandDescriptor) -> CGPath? {
        if let polygons = descriptor.path, !polygons.isEmpty,
           let polygonPath = buildPolygonClipPath(
               polygons,
               origin: CGPoint(x: descriptor.rect.x, y: descriptor.rect.y)
           ) {
            return polygonPath
        }
        if let corner = descriptor.corner, corner > 0 {
            return buildRoundedClipPath(
                size: CGSize(width: descriptor.rect.width, height: descriptor.rect.height),
                corner: corner
            )
        }
        return nil
    }

    private static func buildPolygonClipPath(_ polygons: [Polygon], origin: CGPoint) -> CGPath? {
        let path = CGMutablePath()
        for poly in polygons where poly.isValid() {
            let first = poly.points[0]
            path.move(to: CGPoint(x: first.x - origin.x, y: first.y - origin.y))
            for pt in poly.points.dropFirst() {
                path.addLine(to: CGPoint(x: pt.x - origin.x, y: pt.y - origin.y))
            }
            path.closeSubpath()
        }
        return path.isEmpty ? nil : path
    }

    private static func buildRoundedClipPath(size: CGSize, corner: CGFloat) -> CGPath? {
        guard corner > 0, size.width > 0, size.height > 0 else { return nil }
        let clamped = min(corner, min(size.width, size.height) / 2)
        return CGPath(
            roundedRect: CGRect(origin: .zero, size: size),
            cornerWidth: clamped,
            cornerHeight: clamped,
            transform: nil
        )
    }

    override func layout() {
        super.layout()
        if lastClippedSize != bounds.size {
            applyShapeClip()
        }
        if backdropBlurView != nil, lastBackdropMaskSize != bounds.size {
            updateBackdropMaskIfNeeded()
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview != nil
            ? convert(point, from: superview)
            : NSPoint(x: point.x - frame.origin.x, y: point.y - frame.origin.y)
        guard bounds.contains(local) else { return nil }
        if let clip = localHitClipPath,
           !clip.contains(local, using: .evenOdd) {
            return nil
        }
        return super.hitTest(point)
    }

    private func setupContentView() {
        contentView.translatesAutoresizingMaskIntoConstraints = false
        contentView.wantsLayer = true
        contentView.layer?.backgroundColor = NSColor.clear.cgColor
        contentView.layer?.isOpaque = false
        contentView.setAccessibilityElement(false)
        contentView.setAccessibilityRole(.group)
        addSubview(contentView)

        let pad = descriptor.padding ?? SkinLayoutInsets(top: 0, right: 0, bottom: 0, left: 0)
        let constraints = [
            contentView.topAnchor.constraint(equalTo: topAnchor, constant: pad.top),
            contentView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad.left),
            contentView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad.right),
            contentView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -pad.bottom),
        ]
        NSLayoutConstraint.activate(constraints)
    }

    private func applyShapeClip() {
        guard let layer else { return }
        layer.masksToBounds = true
        lastClippedSize = bounds.size

        if let polygons = descriptor.path, !polygons.isEmpty,
           let polygonPath = Self.buildPolygonClipPath(
               polygons,
               origin: CGPoint(x: descriptor.rect.x, y: descriptor.rect.y)
           ) {
            let mask = shapeMaskLayer ?? CAShapeLayer()
            mask.frame = bounds
            mask.path = polygonPath
            mask.fillRule = .evenOdd
            if shapeMaskLayer == nil {
                layer.mask = mask
                shapeMaskLayer = mask
            }
            layer.cornerRadius = 0
            localHitClipPath = polygonPath
            return
        }

        if shapeMaskLayer != nil {
            layer.mask = nil
            shapeMaskLayer = nil
        }
        if let corner = descriptor.corner, corner > 0 {
            let maxCorner = min(bounds.width, bounds.height) / 2
            layer.cornerRadius = maxCorner > 0 ? min(corner, maxCorner) : corner
            localHitClipPath = Self.buildRoundedClipPath(size: bounds.size, corner: corner)
        } else {
            layer.cornerRadius = 0
            localHitClipPath = nil
        }
    }

    private func configureBackdropIfRequested() {
        guard descriptor.backdrop == .blur else { return }
        let effect = NSVisualEffectView(frame: bounds)
        effect.translatesAutoresizingMaskIntoConstraints = false
        effect.blendingMode = .behindWindow
        effect.material = .hudWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.isOpaque = false
        addSubview(effect)
        NSLayoutConstraint.activate([
            effect.topAnchor.constraint(equalTo: topAnchor),
            effect.leadingAnchor.constraint(equalTo: leadingAnchor),
            effect.trailingAnchor.constraint(equalTo: trailingAnchor),
            effect.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        backdropBlurView = effect
        updateBackdropMaskIfNeeded()
    }

    private func updateBackdropMaskIfNeeded() {
        guard let effect = backdropBlurView else { return }
        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return }

        // Intersect the island's clip path with the window's binary window-pixel
        // mask so behind-window vibrancy never blurs desktop cutouts.
        effect.maskImage = Self.makeBackdropMaskImage(
            size: size,
            descriptor: descriptor,
            sampler: windowAlphaSampler
        )
        lastBackdropMaskSize = size
    }

    private static func makeBackdropMaskImage(
        size: CGSize,
        descriptor: IslandDescriptor,
        sampler: AlphaHitSampler?
    ) -> NSImage {
        let clipPath = buildLocalClipPath(for: descriptor)
        let subMask: CGImage?
        if let sampler {
            let logical = sampler.logicalSize
            let scaleX = CGFloat(sampler.pixelWidth) / max(logical.width, 1)
            let scaleY = CGFloat(sampler.pixelHeight) / max(logical.height, 1)
            let cropPx = CGRect(
                x: descriptor.rect.x * scaleX,
                y: descriptor.rect.y * scaleY,
                width: descriptor.rect.width * scaleX,
                height: descriptor.rect.height * scaleY
            )
            subMask = sampler.makeWindowMaskImage(croppingTo: cropPx)
        } else {
            subMask = nil
        }

        return NSImage(size: size, flipped: true) { drawRect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.clear(drawRect)
            if let clipPath {
                ctx.addPath(clipPath)
                ctx.clip(using: .evenOdd)
            }
            if let subMask {
                ctx.saveGState()
                // CGContext.draw flips into bottom-left coordinates inside a flipped NSImage.
                ctx.translateBy(x: 0, y: drawRect.height)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(subMask, in: drawRect)
                ctx.restoreGState()
                return true
            }
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(drawRect)
            return true
        }
    }

    internal var backdropBlurViewForTesting: NSVisualEffectView? { backdropBlurView }
    internal var maskLayerForTesting: CAShapeLayer? { shapeMaskLayer }
}
