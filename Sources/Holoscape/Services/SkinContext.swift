import AppKit
import QuartzCore

/// The runtime object that chrome views query for their appearance.
///
/// Built once per skin load; the built-in Default path supplies this baseline when no manifest is loaded.
/// Immutable after construction — all mutable state lives in the
/// `ReactiveUniformSnapshot` that drives state variant selection.
///
/// Chrome views call `currentState(for:)` each layout pass to get the
/// appearance for a surface, then `applyFill(to:from:)` and
/// `applyBorderAndCorner(to:from:)` to paint the underlying `CALayer`.
///
/// When no skin is loaded, `SkinContext.builtInDefaults(reactive:)` returns
/// the intentional modern Default visual baseline used by chrome views.
@MainActor
final class SkinContext {

    // MARK: - Resolved appearance types

    struct ResolvedSurface {
        var fill: ResolvedFill
        var border: ResolvedBorder?
        var corner: ResolvedCorner
        var padding: NSEdgeInsets
        var shadow: ResolvedShadow?
        var font: NSFont?
        var text: ResolvedText
        var animation: ResolvedAnimation?
        var marker: StateMarkerDescriptor? = nil
        /// State variants evaluated by `currentState(for:)`. The array is
        /// preserved verbatim from the manifest; evaluation reads from
        /// the reactive snapshot and applies overrides in CSS-cascade
        /// order (later matches overwrite earlier ones).
        var states: [StateVariant]
    }

    enum ResolvedFill {
        case color(NSColor)
        /// Image fill. The fourth associated value is Amplify Task 11's
        /// sprite metadata — non-nil when the manifest declared a
        /// `sprite: { ... }` alongside the image path AND descriptor
        /// validation passed (`SpriteDescriptor.isValid(imageSize:)`).
        /// When present, `applyFill` renders the cell matching the
        /// caller's `spriteState` via `layer.contentsRect` UV offset
        /// rather than cropping the NSImage per state. When nil, the
        /// image renders in its declared tile mode (stretch / tile /
        /// ninepatch).
        case image(NSImage, FillDescriptor.TileMode, NinepatchSidecar?, SpriteDescriptor?)
        case gradient(FillDescriptor.GradientDirection, [GradientStop])
    }

    struct ResolvedBorder {
        let color: NSColor
        let width: CGFloat
    }

    enum ResolvedCorner: Equatable {
        case uniform(CGFloat)
        case asymmetric(topLeft: CGFloat, topRight: CGFloat, bottomRight: CGFloat, bottomLeft: CGFloat)
    }

    struct ResolvedShadow {
        let color: NSColor
        let opacity: Float
        let blur: CGFloat
        let offset: CGSize
    }

    struct ResolvedText {
        let color: NSColor
        let shadow: ResolvedShadow?
    }

    struct ResolvedAnimation {
        /// Fallback curve applied when a per-property override is absent.
        let `default`: ResolvedCurve?
        let fill: ResolvedCurve?
        let corner: ResolvedCurve?
    }

    struct ResolvedCurve {
        let duration: CFTimeInterval
        let timingFunction: CAMediaTimingFunctionName
        let isSpring: Bool
    }

    // MARK: - Public state

    let surfaces: [SurfaceKey: ResolvedSurface]
    let reactive: ReactiveUniformSnapshot
    let fontRegistry: [String: CGFont]
    let imageCache: [String: NSImage]
    let ninepatches: [String: NinepatchSidecar]

    // MARK: - Construction

    init(
        surfaces: [SurfaceKey: ResolvedSurface],
        reactive: ReactiveUniformSnapshot,
        fontRegistry: [String: CGFont] = [:],
        imageCache: [String: NSImage] = [:],
        ninepatches: [String: NinepatchSidecar] = [:]
    ) {
        self.surfaces = surfaces
        self.reactive = reactive
        self.fontRegistry = fontRegistry
        self.imageCache = imageCache
        self.ninepatches = ninepatches
    }

    /// Build a SkinContext whose surfaces all use the built-in Default visual baseline.
    /// Used when no skin is loaded so chrome views always have a context to query.
    static func builtInDefaults(reactive: ReactiveUniformSnapshot) -> SkinContext {
        SkinContext(surfaces: builtInDefaultSurfaces, reactive: reactive)
    }

    // MARK: - Resolution

    /// Return the base surface descriptor (state variants NOT applied).
    /// Falls back to the built-in default for keys not in the manifest.
    func resolve(_ key: SurfaceKey) -> ResolvedSurface {
        surfaces[key] ?? Self.defaultSurface(for: key)
    }

    /// Return the surface with matching state variants applied in CSS-cascade
    /// order (later matches overwrite earlier ones).
    func currentState(for key: SurfaceKey) -> ResolvedSurface {
        currentState(for: key, with: reactive)
    }

    /// Resolve `key` with state variants evaluated against an override
    /// `snapshot` instead of the context's shared one. Lets per-row
    /// views (sidebar tab entries) carry their own state — unread,
    /// notificationKind, connection state — and get correct
    /// per-row matching without polluting the shared snapshot.
    func currentState(for key: SurfaceKey, with snapshot: ReactiveUniformSnapshot) -> ResolvedSurface {
        var resolved = resolve(key)
        guard !resolved.states.isEmpty else { return resolved }
        for variant in resolved.states where evaluateMatch(variant.match, with: snapshot) {
            applyVariant(variant, to: &resolved)
        }
        return resolved
    }

    // MARK: - CALayer application

    /// Apply a resolved surface's fill to the given layer. Handles all three
    /// fill variants: `color` via `backgroundColor`, `image` via `contents`
    /// (with optional ninepatch `contentsCenter`), and `gradient` by
    /// updating or inserting a dedicated `CAGradientLayer` sublayer.
    ///
    /// `backingScale` sets `layer.contentsScale` so image assets render
    /// crisply on Retina displays (Requirement 7.3). Callers that know
    /// the hosting window pass `view.window?.backingScaleFactor ?? 2.0`;
    /// the default of `2.0` is the correct assumption for modern Macs
    /// when the window isn't yet available.
    func applyFill(
        to layer: CALayer,
        from resolved: ResolvedSurface,
        backingScale: CGFloat = 2.0,
        spriteState: SpriteState = .normal
    ) {
        layer.contentsScale = backingScale

        switch resolved.fill {
        case .color(let color):
            removeGradientSublayer(from: layer)
            layer.backgroundColor = color.cgColor
            layer.contents = nil
            layer.contentsCenter = CGRect(x: 0, y: 0, width: 1, height: 1)
            layer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        case .image(let image, let tile, let ninepatch, let sprite):
            removeGradientSublayer(from: layer)
            layer.backgroundColor = nil
            layer.contents = image
            if let sprite, Self.shouldRenderSprites(for: layer) {
                // Amplify Task 11 — sprite sheet. Full sheet goes into
                // layer.contents; layer.contentsRect picks the cell.
                // State transitions later only mutate contentsRect —
                // no per-state CGImage reallocation.
                applySpriteCell(sprite: sprite, state: spriteState, to: layer,
                                imageSize: image.size)
            } else {
                // Non-sprite image (or density == .minimal): fall back
                // to existing tile-mode path. Reset contentsRect to the
                // unit square so a prior sprite-cell UV doesn't leak.
                layer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
                applyTileMode(tile, image: image, ninepatch: ninepatch, to: layer, imageSize: image.size)
            }
        case .gradient(let direction, let stops):
            layer.backgroundColor = nil
            layer.contents = nil
            layer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
            applyGradientSublayer(direction: direction, stops: stops, to: layer)
        }
    }

    /// Compute + apply the UV rectangle for the current sprite state.
    ///
    /// Fallback chain (Requirement 5.3):
    ///   1. `stateMap[state]` present → use its cell
    ///   2. `stateMap["normal"]` present → use that
    ///   3. Otherwise → full sheet in stretch mode (unit contentsRect)
    ///
    /// The UV rect is `(col * cellW / imageW, row * cellH / imageH,
    /// cellW / imageW, cellH / imageH)`. `layer.contentsGravity` is
    /// `.resize` so the selected cell fills the layer bounds regardless
    /// of aspect ratio — consistent with how sprite-sheet buttons
    /// render in Winamp-style skins.
    private func applySpriteCell(
        sprite: SpriteDescriptor,
        state: SpriteState,
        to layer: CALayer,
        imageSize: CGSize
    ) {
        let key = state.rawValue
        let cell = sprite.stateMap[key]
            ?? sprite.stateMap[SpriteState.normal.rawValue]

        guard let cell else {
            // Neither state's cell nor `normal` is mapped — fall back
            // to full-sheet stretch. Documented behavior (Req 5.3).
            // Log once per fallback so the skin author sees which
            // state their stateMap is missing — Req 13.4 / Task 21.3.
            NSLog("SkinContext: sprite stateMap has no cell for state '\(key)' and no 'normal' fallback; falling back to full-sheet stretch")
            layer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
            layer.contentsGravity = .resize
            return
        }

        guard imageSize.width > 0, imageSize.height > 0 else {
            NSLog("SkinContext: sprite sheet has zero dimension (\(imageSize)); falling back to unit contentsRect")
            layer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
            layer.contentsGravity = .resize
            return
        }

        let u = CGFloat(cell.col * sprite.cellWidth) / imageSize.width
        let v = CGFloat(cell.row * sprite.cellHeight) / imageSize.height
        let w = CGFloat(sprite.cellWidth) / imageSize.width
        let h = CGFloat(sprite.cellHeight) / imageSize.height
        layer.contentsRect = CGRect(x: u, y: v, width: w, height: h)
        layer.contentsGravity = .resize
    }

    /// Amplify Task 11.6 — density-mode gate. Density `.minimal`
    /// suppresses sprite slicing and falls back to full-sheet stretch
    /// rendering (Req 5.6 / 11.2). `.full` or no manager attached =
    /// render sprites. Read via a layer-associated `DensityModeManager`
    /// reference; falls back to true (render) if no manager is wired.
    ///
    /// Method is static + layer-anchored so tests can flip the result
    /// without spinning up a full context. Production call path reads
    /// the manager from the SkinContext via an ambient property (set
    /// at MainWindowController wiring time).
    private static func shouldRenderSprites(for layer: CALayer) -> Bool {
        return Self.ambientDensityManager?.shouldRenderSprites() ?? true
    }

    /// Ambient density manager for sprite rendering. Set once by
    /// MainWindowController at init time (when the manager is constructed).
    /// A property-level reference rather than an instance property keeps
    /// applyFill's signature unchanged and lets per-surface sprite
    /// decisions use the same density state as the rest of the chrome.
    nonisolated(unsafe) static var ambientDensityManager: DensityModeManager?

    /// Apply border and corner radius to the layer. Shadow was
    /// originally bundled here; Amplify Task 15 split it into its
    /// own `applyShadow(to:from:)` helper so chrome views can opt
    /// in to shadow independently (e.g., shadow on the container
    /// but not on rows). `applyBorderAndCorner` now delegates so
    /// legacy callers keep working.
    func applyBorderAndCorner(
        to layer: CALayer,
        from resolved: ResolvedSurface,
        clampCornerToHalfHeight: CGFloat? = nil
    ) {
        if let border = resolved.border {
            layer.borderColor = border.color.cgColor
            layer.borderWidth = border.width
        } else {
            layer.borderColor = nil
            layer.borderWidth = 0
        }

        switch resolved.corner {
        case .uniform(let r):
            // Amplify Requirement 7.5 — when a caller passes a clamp
            // height (typically for pill-shape tab buttons), cap the
            // uniform radius at `height / 2`. Unclamped, a skin that
            // declares `corner: 9999` would otherwise collapse the
            // button into a circle whose radius exceeds its bounds.
            let applied: CGFloat
            if let clampHeight = clampCornerToHalfHeight {
                applied = min(r, clampHeight / 2)
            } else {
                applied = r
            }
            layer.cornerRadius = applied
            layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        case .asymmetric(let tl, let tr, let br, let bl):
            // CALayer supports one radius per layer. For asymmetric corners
            // we approximate by picking the max and masking to the corners
            // that use it. True per-corner radii require a mask layer with
            // a bezier path — deferred until we see a skin that needs it.
            let maxRadius = max(max(tl, tr), max(br, bl))
            layer.cornerRadius = maxRadius
            var mask: CACornerMask = []
            if tl > 0 { mask.insert(.layerMinXMinYCorner) }
            if tr > 0 { mask.insert(.layerMaxXMinYCorner) }
            if bl > 0 { mask.insert(.layerMinXMaxYCorner) }
            if br > 0 { mask.insert(.layerMaxXMaxYCorner) }
            layer.maskedCorners = mask
        }

        applyShadow(to: layer, from: resolved)
    }

    /// Apply shadow properties to the layer. When the resolved
    /// surface has no shadow descriptor, `shadowOpacity` is zeroed so
    /// a previously-applied skin's shadow doesn't persist through a
    /// skin switch that drops the shadow. Other shadow properties
    /// are left alone — setting them to nil/zero would fight with
    /// CALayer's implicit-animation machinery on the hot path.
    ///
    /// Split out from `applyBorderAndCorner` per Amplify Task 15.1.
    /// Chrome views that want shadow-only application (e.g., outer
    /// glow on a container without a border) call this directly.
    func applyShadow(to layer: CALayer, from resolved: ResolvedSurface) {
        if let shadow = resolved.shadow {
            layer.shadowColor = shadow.color.cgColor
            layer.shadowOpacity = shadow.opacity
            layer.shadowRadius = shadow.blur
            layer.shadowOffset = shadow.offset
        } else {
            layer.shadowOpacity = 0
        }
    }

    // MARK: - Match expression evaluation

    /// Evaluate a match expression against the current reactive snapshot.
    /// Multi-key matches are combined with logical AND. Unknown keys or
    /// operators are logged once and treated as non-matching.
    func evaluateMatch(_ expr: MatchExpression) -> Bool {
        evaluateMatch(expr, with: reactive)
    }

    func evaluateMatch(_ expr: MatchExpression, with snapshot: ReactiveUniformSnapshot) -> Bool {
        for (key, value) in expr.conditions {
            if !evaluateCondition(key: key, value: value, snapshot: snapshot) {
                return false
            }
        }
        return true
    }

    private func evaluateCondition(key: String, value: MatchValue, snapshot: ReactiveUniformSnapshot) -> Bool {
        // Special-case `timeSince` — the key is the JSON literal, the value
        // is a nested dict keyed by timestamp uniform name.
        if key == "timeSince" {
            guard case .timeSince(let nested) = value else { return false }
            return evaluateTimeSince(nested, snapshot: snapshot)
        }

        // All other keys read an Int32 scalar from the snapshot.
        guard let snapshotValue = snapshot.intValue(forMatchKey: key) else {
            // Unknown match key — log and skip (Requirement 12.3).
            NSLog("SkinContext: unknown match key '\(key)', skipping")
            return false
        }
        let snapshot = Double(snapshotValue)

        switch value {
        case .scalar(let target):
            return snapshot == target
        case .operators(let ops):
            for (op, target) in ops {
                if !applyOperator(op, snapshot: snapshot, target: target) {
                    return false
                }
            }
            return true
        case .timeSince:
            // timeSince appearing as value with a non-"timeSince" key is
            // malformed — treat as non-matching.
            NSLog("SkinContext: timeSince value under non-timeSince key '\(key)', skipping")
            return false
        }
    }

    /// Evaluate a `timeSince` expression. Nested dict keys are timestamp
    /// uniform names (e.g., `iTimeAgentStateChange`); values are the
    /// scalar-or-operators expressions to compare elapsed seconds against.
    private func evaluateTimeSince(_ nested: [String: MatchValue], snapshot: ReactiveUniformSnapshot) -> Bool {
        for (uniformName, condition) in nested {
            guard let stamp = snapshot.timestamp(named: uniformName) else {
                NSLog("SkinContext: unknown timestamp '\(uniformName)' in timeSince, skipping")
                return false
            }
            let elapsed = CFAbsoluteTimeGetCurrent() - stamp
            switch condition {
            case .scalar(let target):
                if elapsed != target { return false }
            case .operators(let ops):
                for (op, target) in ops {
                    if !applyOperator(op, snapshot: elapsed, target: target) {
                        return false
                    }
                }
            case .timeSince:
                return false  // Nested timeSince inside timeSince is nonsense.
            }
        }
        return true
    }

    private func applyOperator(_ op: String, snapshot: Double, target: Double) -> Bool {
        switch op {
        case "$eq":  return snapshot == target
        case "$ne":  return snapshot != target
        case "$gt":  return snapshot >  target
        case "$gte": return snapshot >= target
        case "$lt":  return snapshot <  target
        case "$lte": return snapshot <= target
        default:
            NSLog("SkinContext: unknown operator '\(op)', skipping")
            return false
        }
    }

    // MARK: - State variant application

    private func applyVariant(_ variant: StateVariant, to resolved: inout ResolvedSurface) {
        if let fill = variant.fill {
            if let converted = Self.convertFill(
                fill,
                imageCache: imageCache,
                ninepatches: ninepatches
            ) {
                resolved.fill = converted
            }
        }
        if let border = variant.border, let converted = Self.convertBorder(border) {
            resolved.border = converted
        }
        if let corner = variant.corner {
            resolved.corner = Self.convertCorner(corner)
        }
        if let animation = variant.animation {
            resolved.animation = Self.convertAnimation(animation)
        }
        if let text = variant.text, let converted = Self.convertText(text) {
            resolved.text = converted
        }
        if let marker = variant.marker {
            resolved.marker = marker
        }
    }

    // MARK: - Image / gradient / fill helpers

    private func applyTileMode(_ mode: FillDescriptor.TileMode, image: NSImage, ninepatch: NinepatchSidecar?, to layer: CALayer, imageSize: CGSize) {
        switch mode {
        case .stretch:
            layer.contentsGravity = .resize
            layer.contentsCenter = CGRect(x: 0, y: 0, width: 1, height: 1)
        case .tile:
            layer.contents = nil
            layer.contentsCenter = CGRect(x: 0, y: 0, width: 1, height: 1)
            layer.backgroundColor = NSColor(patternImage: image).cgColor
        case .ninepatch:
            guard let sidecar = ninepatch, sidecar.isValid, imageSize.width > 0, imageSize.height > 0 else {
                // Fall back to stretch for invalid ninepatch (Requirement 7.5).
                layer.contentsGravity = .resize
                layer.contentsCenter = CGRect(x: 0, y: 0, width: 1, height: 1)
                return
            }
            let x = CGFloat(sidecar.stretchX[0]) / imageSize.width
            let width = CGFloat(sidecar.stretchX[1] - sidecar.stretchX[0]) / imageSize.width
            let y = CGFloat(sidecar.stretchY[0]) / imageSize.height
            let height = CGFloat(sidecar.stretchY[1] - sidecar.stretchY[0]) / imageSize.height
            layer.contentsCenter = CGRect(x: x, y: y, width: width, height: height)
            layer.contentsGravity = .resize
        }
    }

    private static let gradientSublayerName = "holoscape.skin.gradient"

    private func removeGradientSublayer(from layer: CALayer) {
        layer.sublayers?.removeAll { $0.name == Self.gradientSublayerName }
    }

    private func applyGradientSublayer(direction: FillDescriptor.GradientDirection, stops: [GradientStop], to layer: CALayer) {
        // Parse each stop's hex; abort the gradient if any stop has an
        // invalid color (mismatched colors/locations produces undefined
        // CAGradientLayer output). Caller falls back to no fill, which
        // shows the layer's existing backgroundColor.
        var cgColors: [CGColor] = []
        cgColors.reserveCapacity(stops.count)
        for stop in stops {
            guard let color = NSColor(hex: stop.color) else {
                NSLog("SkinContext: gradient stop has invalid hex '\(stop.color)', falling back to solid color")
                removeGradientSublayer(from: layer)
                return
            }
            cgColors.append(color.cgColor)
        }
        guard cgColors.count == stops.count else {
            NSLog("SkinContext: gradient color count mismatch (\(cgColors.count) vs \(stops.count) stops)")
            removeGradientSublayer(from: layer)
            return
        }

        let existing = layer.sublayers?.first { $0.name == Self.gradientSublayerName } as? CAGradientLayer
        let gradient = existing ?? CAGradientLayer()
        if existing == nil {
            gradient.name = Self.gradientSublayerName
            gradient.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        }
        gradient.frame = layer.bounds
        gradient.colors = cgColors
        gradient.locations = stops.map { NSNumber(value: $0.offset) }
        switch direction {
        case .vertical:
            gradient.startPoint = CGPoint(x: 0.5, y: 0)
            gradient.endPoint = CGPoint(x: 0.5, y: 1)
        case .horizontal:
            gradient.startPoint = CGPoint(x: 0, y: 0.5)
            gradient.endPoint = CGPoint(x: 1, y: 0.5)
        }
        if existing == nil {
            layer.insertSublayer(gradient, at: 0)
        }
    }

    // MARK: - Descriptor → ResolvedSurface conversion

    /// Convert a parsed `SurfaceDescriptor` from a skin manifest into the
    /// runtime `ResolvedSurface` used by chrome views. Missing fields fall
    /// back to the default for that surface key.
    ///
    /// `ninepatches` maps manifest image paths to their loaded `.ninepatch.json`
    /// sidecars. `SkinEngine.loadComposite` builds this map alongside the
    /// image cache so image fills with `tile: "ninepatch"` can resolve their
    /// stretch regions. Default empty dict keeps existing callers (tests,
    /// legacy apply path) compatible — they get `nil` sidecars which is
    /// the pre-wiring behavior.
    static func convert(
        _ descriptor: SurfaceDescriptor,
        for key: SurfaceKey,
        imageCache: [String: NSImage] = [:],
        ninepatches: [String: NinepatchSidecar] = [:]
    ) -> ResolvedSurface {
        var base = defaultSurface(for: key)
        if let fill = descriptor.fill,
           let converted = convertFill(fill, imageCache: imageCache, ninepatches: ninepatches) {
            base.fill = converted
        }
        if let border = descriptor.border, let converted = convertBorder(border) {
            base.border = converted
        }
        if let corner = descriptor.corner {
            base.corner = convertCorner(corner)
        }
        if let padding = descriptor.padding {
            base.padding = NSEdgeInsets(top: padding.top, left: padding.left, bottom: padding.bottom, right: padding.right)
        }
        if let shadow = descriptor.shadow, let converted = convertShadow(shadow) {
            base.shadow = converted
        }
        if let font = descriptor.font, let converted = convertFont(font) {
            base.font = converted
        }
        if let text = descriptor.text, let converted = convertText(text) {
            base.text = converted
        }
        if let animation = descriptor.animation {
            base.animation = convertAnimation(animation)
        }
        if let marker = descriptor.marker {
            base.marker = marker
        }
        if let states = descriptor.states {
            base.states = states
        }
        return base
    }

    private static func convertFill(
        _ fill: FillDescriptor,
        imageCache: [String: NSImage],
        ninepatches: [String: NinepatchSidecar] = [:]
    ) -> ResolvedFill? {
        switch fill {
        case .color(let hex):
            guard let color = NSColor(hex: hex) else { return nil }
            return .color(color)
        case .image(let path, let tile, let sprite):
            // Amplify Task 11.2 — sprite descriptors validate at load
            // time. An invalid sprite (dimension mismatch, out-of-bounds
            // cell) is dropped here so the render path never has to
            // guard against it. `applyFill` receives sprite = nil and
            // falls back to the declared tile mode (stretch-mode fill).
            guard let image = imageCache[path] else {
                NSLog("SkinContext: image '\(path)' not in cache, fill falls back")
                return nil
            }
            let validatedSprite: SpriteDescriptor?
            if let sprite, sprite.isValid(imageSize: image.size) {
                validatedSprite = sprite
            } else {
                if sprite != nil {
                    NSLog("SkinContext: sprite descriptor for '\(path)' failed isValid(imageSize:); falling back to stretch")
                }
                validatedSprite = nil
            }
            // Ninepatch sidecar lookup — callers (SkinEngine.loadComposite)
            // populate the ninepatches dict keyed by the manifest image path.
            // A nil sidecar here is the legitimate "no sidecar file exists"
            // case; applyTileMode treats ninepatch-without-sidecar as the
            // stretch fallback.
            return .image(image, tile, ninepatches[path], validatedSprite)
        case .gradient(let direction, let stops):
            guard stops.count >= 2 else { return nil }
            return .gradient(direction, stops)
        }
    }

    private static func convertBorder(_ border: BorderDescriptor) -> ResolvedBorder? {
        guard let color = NSColor(hex: border.color) else { return nil }
        return ResolvedBorder(color: color, width: CGFloat(border.width))
    }

    private static func convertCorner(_ corner: CornerDescriptor) -> ResolvedCorner {
        switch corner {
        case .uniform(let r):
            return .uniform(CGFloat(r))
        case .asymmetric(let tl, let tr, let br, let bl):
            return .asymmetric(topLeft: CGFloat(tl), topRight: CGFloat(tr), bottomRight: CGFloat(br), bottomLeft: CGFloat(bl))
        }
    }

    private static func convertShadow(_ shadow: ShadowDescriptor) -> ResolvedShadow? {
        guard let color = NSColor(hex: shadow.color) else { return nil }
        return ResolvedShadow(
            color: color,
            opacity: Float(shadow.opacity),
            blur: CGFloat(shadow.blur),
            offset: CGSize(width: shadow.offsetX, height: shadow.offsetY)
        )
    }

    private static func convertFont(_ font: FontDescriptor) -> NSFont? {
        let size = CGFloat(font.size)
        let family = font.family.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let weight = systemFontWeight(named: font.weight)
        switch family {
        case "system", "system-ui", "-apple-system", ".applesystemuifont",
             "sf pro", "sf pro text", "sf pro display":
            return NSFont.systemFont(ofSize: size, weight: weight)
        case "sf mono", "sfmono":
            return NSFont.monospacedSystemFont(ofSize: size, weight: weight)
        default:
            return NSFont(name: font.family, size: size)
                ?? NSFont.monospacedSystemFont(ofSize: size, weight: weight)
        }
    }

    private static func systemFontWeight(named name: String?) -> NSFont.Weight {
        switch name?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "ultralight", "ultra-light": return .ultraLight
        case "thin": return .thin
        case "light": return .light
        case "medium": return .medium
        case "semibold", "semi-bold", "demibold", "demi-bold": return .semibold
        case "bold": return .bold
        case "heavy": return .heavy
        case "black": return .black
        default: return .regular
        }
    }

    // MARK: - Runtime font resolution (Amplify Task 13)

    /// Resolve a surface's font at runtime, preferring skin-registered
    /// fonts (from `SkinEngine.registerFonts` CTFontManager process
    /// scope) before system lookup. Three-step fallback chain,
    /// guaranteed to terminate (Property 8):
    ///
    ///   1. `fontRegistry[family]` — skin-shipped font registered via
    ///      `CTFontManagerRegisterFontsForURL(_, .process, _)` at
    ///      skin-load time. Keyed by PostScript name.
    ///   2. System aliases such as `"SF Pro"` / `"SF Mono"`, then
    ///      `NSFont(name: family, size:)` for installed fonts.
    ///   3. `NSFont.monospacedSystemFont(ofSize:weight:)` — guaranteed
    ///      fallback; never returns nil. Chrome views that call this
    ///      method always get a renderable font.
    ///
    /// Returns `nil` only when the surface has no FontDescriptor —
    /// chrome views interpret that as "keep the pre-Amplify hardcoded
    /// font" (don't overwrite).
    func resolvedFont(for key: SurfaceKey) -> NSFont? {
        guard let resolved = surfaces[key], let font = resolved.font else {
            // No surface defined, or surface defined without a font
            // descriptor. Caller preserves the pre-Amplify font.
            return nil
        }
        // `resolved.font` was populated at build time by `convertFont`,
        // which DOESN'T know about the registry. Redirect through the
        // registry lookup first. The FontDescriptor's family/size live
        // on the raw descriptor — but we've lost that at resolve time.
        // Use the font's postScriptName + size as the registry key and
        // fall through to the already-resolved font when no match.
        if let psName = font.fontDescriptor.postscriptName,
           let cgFont = fontRegistry[psName] {
            let size = font.pointSize
            let resolved = CTFontCreateWithGraphicsFont(cgFont, size, nil, nil)
            return resolved as NSFont
        }
        // Registry miss — keep the font convertFont already resolved
        // (NSFont(name:) or monospacedSystem fallback). Guaranteed
        // non-nil per convertFont's chain.
        return font
    }

    private static func convertText(_ text: TextDescriptor) -> ResolvedText? {
        guard let color = NSColor(hex: text.color) else { return nil }
        return ResolvedText(color: color, shadow: text.shadow.flatMap(convertShadow))
    }

    private static func convertAnimation(_ animation: AnimationDescriptor) -> ResolvedAnimation {
        return ResolvedAnimation(
            default: animation.default.flatMap(convertCurve),
            fill: animation.fill.flatMap(convertCurve),
            corner: animation.corner.flatMap(convertCurve)
        )
    }

    private static func convertCurve(_ curve: CurveDescriptor) -> ResolvedCurve {
        let duration = CFTimeInterval(curve.duration)
        switch curve.curve {
        case "linear":     return ResolvedCurve(duration: duration, timingFunction: .linear, isSpring: false)
        case "easeIn":     return ResolvedCurve(duration: duration, timingFunction: .easeIn, isSpring: false)
        case "easeOut":    return ResolvedCurve(duration: duration, timingFunction: .easeOut, isSpring: false)
        case "easeInEaseOut", "easeInOut":
            return ResolvedCurve(duration: duration, timingFunction: .easeInEaseOut, isSpring: false)
        case "spring":     return ResolvedCurve(duration: duration, timingFunction: .default, isSpring: true)
        default:           return ResolvedCurve(duration: duration, timingFunction: .default, isSpring: false)
        }
    }

    // MARK: - Built-in defaults

    /// Built-in Default surface values provide a contemporary neutral/cool
    /// dark baseline even when no skin manifest is present.
    /// Transparent and non-rendering surfaces remain transparent.
    /// No skin is still a deliberate visual choice.
    ///
    /// A handful of surfaces seed state variants for notification and
    /// connection semantics. Per-entry snapshots let two sidebar rows
    /// resolve to different colors at the same time.
    private static let builtInDefaultSurfaces: [SurfaceKey: ResolvedSurface] = Dictionary(
        uniqueKeysWithValues: SurfaceKey.allCases.map { ($0, buildDefaultSurface(for: $0)) }
    )

    static func defaultSurface(for key: SurfaceKey) -> ResolvedSurface {
        builtInDefaultSurfaces[key]!
    }

    private static func buildDefaultSurface(for key: SurfaceKey) -> ResolvedSurface {
        let fill: ResolvedFill
        switch key {
        case .windowBackground, .windowTitleBar:
            fill = .color(NSColor(hex: "#10151d")!)
        case .tabBarContainer:
            fill = .color(NSColor(hex: "#121b27")!)
        case .tabBarTabActive:
            fill = .color(NSColor(hex: "#24485b")!)
        case .tabBarTabIdle:
            fill = .color(NSColor(hex: "#173a35")!)
        case .tabBarTabPermission:
            fill = .color(NSColor(hex: "#4a391f")!)
        case .tabBarTabNormal, .tabBarTabUnreadMarker:
            fill = .color(NSColor.clear)
        case .sidebarContainer:
            fill = .color(NSColor(hex: "#121b27")!)
        case .sidebarRowNormal:
            fill = .color(NSColor.clear)
        case .sidebarRowHover:
            fill = .color(NSColor(hex: "#1a2938")!)
        case .sidebarRowSelected:
            fill = .color(NSColor(hex: "#24485b")!)
        case .sidebarRowIndicator:
            // Base is "active/usable" green so an unmatched connection-state
            // variant still produces a visible dot (bug-visible rather
            // than silently invisible). Variants override for the
            // needs-approval, error/disconnected, and stale states.
            fill = .color(NSColor(hex: "#4fd1a5")!)
        case .sidebarSectionHeader:
            fill = .color(NSColor.clear)
        case .inputBoxContainer, .inputBoxField:
            fill = .color(NSColor(hex: "#182331")!)
        case .inputBoxPlaceholder:
            fill = .color(NSColor.clear)
        case .sessionLauncherContainer:
            fill = .color(NSColor(hex: "#121b27")!)
        case .sessionLauncherRow:
            fill = .color(NSColor.clear)
        case .splitPaneDivider:
            fill = .color(NSColor(hex: "#24485b")!)
        case .terminalContainerPadding:
            fill = .color(NSColor(hex: "#10151d")!)
        case .settingsPanel, .dialogContainer:
            fill = .color(NSColor(hex: "#182331")!)

        // MARK: Amplify (v3) defaults
        //
        // The 13 v3 surfaces use the same modern Default baseline when a
        // manifest omits them. Consumers can still override them with
        // sprite-sheet, Reader Mode, or shaped-window descriptors.
        case .tabBarTabHover, .tabBarTabPressed:
            // Match tabBarTabActive hue so sprite-less v3 skins still
            // show a reasonable hover/pressed color. Sprite sheets
            // override via FillDescriptor.image(sprite:).
            fill = .color(NSColor(hex: "#24485b")!)
        case .sidebarRowPressed:
            // Darker sibling of sidebarRowSelected for press feedback.
            fill = .color(NSColor(hex: "#1b3040")!)
        case .sessionLauncherButtonNormal:
            fill = .color(NSColor.clear)
        case .sessionLauncherButtonHover:
            fill = .color(NSColor(hex: "#24485b")!)
        case .sessionLauncherButtonPressed:
            fill = .color(NSColor(hex: "#1b3040")!)
        case .readerPanelBackground, .readerPanelTitleBar:
            // Match window chrome so Reader Mode doesn't pop on first
            // present. ReaderModeController overrides when a v3 skin
            // declares reader surfaces (Task 17).
            fill = .color(NSColor(hex: "#10151d")!)
        case .readerPanelCloseButtonNormal:
            fill = .color(NSColor.clear)
        case .readerPanelCloseButtonHover:
            fill = .color(NSColor(hex: "#24485b")!)
        case .readerPanelCloseButtonPressed:
            fill = .color(NSColor(hex: "#1b3040")!)
        case .windowShape, .windowDragHandle:
            // Non-rendering surfaces — windowShape carries the mask path
            // semantics, windowDragHandle carries drag-region cursor
            // semantics. Both return clear fills so a consumer that
            // accidentally paints them gets invisible output rather than
            // a visible default color bleeding through.
            fill = .color(NSColor.clear)
        }

        let text = defaultText(for: key)
        let states = defaultStates(for: key)
        return ResolvedSurface(
            fill: fill,
            border: defaultBorder(for: key),
            corner: .uniform(defaultCornerRadius(for: key)),
            padding: defaultPadding(for: key),
            shadow: nil,
            font: defaultFont(for: key),
            text: text,
            animation: defaultAnimation(for: key),
            marker: defaultMarker(for: key),
            states: states
        )
    }

    /// Built-in default text color. State variants provide semantic accents;
    /// normal sidebar rows use the quieter secondary label color.
    private static func defaultText(for key: SurfaceKey) -> ResolvedText {
        switch key {
        case .sidebarRowNormal, .sidebarRowHover:
            return ResolvedText(color: NSColor(hex: "#c5d4df")!, shadow: nil)
        default:
            return ResolvedText(color: NSColor(hex: "#e7f2f8")!, shadow: nil)
        }
    }

    private static func defaultBorder(for key: SurfaceKey) -> ResolvedBorder? {
        switch key {
        case .tabBarContainer, .inputBoxContainer, .inputBoxField,
             .sessionLauncherContainer, .settingsPanel, .dialogContainer,
             .readerPanelBackground:
            return ResolvedBorder(color: NSColor(hex: "#2c4354")!, width: 1)
        default:
            return nil
        }
    }

    private static func defaultCornerRadius(for key: SurfaceKey) -> Double {
        switch key {
        case .tabBarContainer:
            return 10
        case .tabBarTabActive, .tabBarTabIdle, .tabBarTabPermission,
             .tabBarTabHover, .tabBarTabPressed,
             .sidebarRowSelected, .sidebarRowHover, .sidebarRowPressed,
             .sessionLauncherRow, .sessionLauncherButtonNormal,
             .sessionLauncherButtonHover, .sessionLauncherButtonPressed:
            return 8
        case .inputBoxContainer:
            return 12
        case .inputBoxField:
            return 9
        case .sessionLauncherContainer, .settingsPanel, .dialogContainer:
            return 14
        case .readerPanelBackground, .readerPanelTitleBar:
            return 12
        default:
            return 0
        }
    }

    private static func defaultPadding(for key: SurfaceKey) -> NSEdgeInsets {
        switch key {
        case .inputBoxContainer, .inputBoxField:
            return NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        case .sessionLauncherContainer, .settingsPanel, .dialogContainer,
             .readerPanelBackground:
            return NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        case .tabBarTabActive, .tabBarTabIdle, .tabBarTabPermission,
             .sessionLauncherRow:
            return NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        default:
            return NSEdgeInsets()
        }
    }

    private static func defaultFont(for key: SurfaceKey) -> NSFont? {
        switch key {
        case .inputBoxField, .inputBoxPlaceholder:
            return NSFont.systemFont(ofSize: 14, weight: .regular)
        case .tabBarTabActive, .tabBarTabIdle, .tabBarTabPermission,
             .tabBarTabNormal, .sidebarRowNormal, .sidebarRowSelected,
             .sidebarRowHover, .sidebarSectionHeader, .sessionLauncherRow,
             .sessionLauncherButtonNormal, .sessionLauncherButtonHover,
             .sessionLauncherButtonPressed, .settingsPanel, .dialogContainer:
            return NSFont.systemFont(ofSize: 13, weight: .regular)
        default:
            return nil
        }
    }

    private static func defaultAnimation(for key: SurfaceKey) -> ResolvedAnimation? {
        switch key {
        case .tabBarTabActive, .tabBarTabIdle, .tabBarTabPermission,
             .tabBarTabHover, .tabBarTabPressed,
             .sidebarRowSelected, .sidebarRowHover, .sidebarRowPressed,
             .inputBoxField, .sessionLauncherRow,
             .sessionLauncherButtonNormal, .sessionLauncherButtonHover,
             .sessionLauncherButtonPressed:
            let curve = ResolvedCurve(duration: 0.16, timingFunction: .easeInEaseOut, isSpring: false)
            return ResolvedAnimation(default: curve, fill: curve, corner: curve)
        default:
            return nil
        }
    }

    private static func defaultMarker(for key: SurfaceKey) -> StateMarkerDescriptor? {
        key == .sidebarRowIndicator ? StateMarkerDescriptor(symbol: "•") : nil
    }

    // Built-in Default state variants are shared with the standalone fallback.
    /// Notification, durable connection truth, border emphasis, and marker
    /// symbols resolve from each view's snapshot. Symbols and border weights
    /// keep the required states distinct without depending on color alone.
    private static func defaultStates(for key: SurfaceKey) -> [StateVariant] {
        switch key {
        case .sidebarRowNormal:
            return [
                StateVariant(
                    name: "unread",
                    match: MatchExpression(conditions: [
                        "channelUnread": .operators(["$gte": 1]),
                    ]),
                    fill: .color("#203447"),
                    text: TextDescriptor(color: "#e7f2f8", shadow: nil)
                ),
                StateVariant(
                    name: "idle",
                    match: MatchExpression(conditions: [
                        "notificationKind": .scalar(1),
                    ]),
                    fill: .color("#173a35"),
                    text: TextDescriptor(color: "#75e6bd", shadow: nil)
                ),
                StateVariant(
                    name: "permission",
                    match: MatchExpression(conditions: [
                        "notificationKind": .scalar(2),
                    ]),
                    fill: .color("#4a391f"),
                    border: BorderDescriptor(color: "#f0c674", width: 2),
                    text: TextDescriptor(color: "#f0c674", shadow: nil),
                    marker: StateMarkerDescriptor(symbol: "!")
                ),
            ] + requiredChannelStateVariants()
        case .sidebarRowSelected, .tabBarTabActive, .tabBarTabNormal,
             .tabBarTabIdle, .tabBarTabPermission:
            return requiredChannelStateVariants()
        case .sidebarRowIndicator:
            return [
                StateVariant(
                    name: "running",
                    match: MatchExpression(conditions: [
                        "agentState": .scalar(1),
                        "channelConnectionState": .scalar(0),
                    ]),
                    border: BorderDescriptor(color: "#4fd1a5", width: 1),
                    marker: StateMarkerDescriptor(symbol: "▶")
                ),
                StateVariant(
                    name: "needs-approval",
                    match: MatchExpression(conditions: [
                        "channelConnectionState": .scalar(1),
                    ]),
                    fill: .color("#f0c674"),
                    border: BorderDescriptor(color: "#f0c674", width: 1),
                    marker: StateMarkerDescriptor(symbol: "!")
                ),
                StateVariant(
                    name: "error",
                    match: MatchExpression(conditions: [
                        "channelConnectionState": .scalar(2),
                    ]),
                    fill: .color("#ff6b6b"),
                    border: BorderDescriptor(color: "#ff6b6b", width: 1),
                    marker: StateMarkerDescriptor(symbol: "×")
                ),
                StateVariant(
                    name: "stale",
                    match: MatchExpression(conditions: [
                        "channelConnectionState": .scalar(3),
                    ]),
                    fill: .color("#b49cff"),
                    border: BorderDescriptor(color: "#b49cff", width: 1),
                    marker: StateMarkerDescriptor(symbol: "◌")
                ),
            ]
        default:
            return []
        }
    }

    private static func requiredChannelStateVariants() -> [StateVariant] {
        [
            StateVariant(
                name: "running",
                match: MatchExpression(conditions: [
                    "agentState": .scalar(1),
                    "channelConnectionState": .scalar(0),
                ]),
                border: BorderDescriptor(color: "#4fd1a5", width: 1),
                marker: StateMarkerDescriptor(symbol: "▶")
            ),
            StateVariant(
                name: "needs-approval",
                match: MatchExpression(conditions: ["channelConnectionState": .scalar(1)]),
                fill: .color("#4a391f"),
                border: BorderDescriptor(color: "#f0c674", width: 2),
                text: TextDescriptor(color: "#f0c674", shadow: nil),
                marker: StateMarkerDescriptor(symbol: "!")
            ),
            StateVariant(
                name: "error",
                match: MatchExpression(conditions: ["channelConnectionState": .scalar(2)]),
                border: BorderDescriptor(color: "#ff6b6b", width: 2),
                marker: StateMarkerDescriptor(symbol: "×")
            ),
            StateVariant(
                name: "stale",
                match: MatchExpression(conditions: ["channelConnectionState": .scalar(3)]),
                border: BorderDescriptor(color: "#b49cff", width: 1),
                marker: StateMarkerDescriptor(symbol: "◌")
            ),
        ]
    }
}

// MARK: - NSColor hex helper

extension NSColor {
    /// Parse `#rgb`, `#rgba`, `#rrggbb`, or `#rrggbbaa`. Returns nil for
    /// malformed input. Ignores leading `#` if present.
    convenience init?(hex: String) {
        @inline(__always)
        func nibble(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 0x30...0x39: return byte - 0x30
            case 0x41...0x46: return byte - 0x41 + 10
            case 0x61...0x66: return byte - 0x61 + 10
            default: return nil
            }
        }

        let utf8 = hex.utf8
        var index = utf8.startIndex
        if index < utf8.endIndex && utf8[index] == 0x23 {
            index = utf8.index(after: index)
        }
        let digitCount = utf8.distance(from: index, to: utf8.endIndex)

        @inline(__always)
        func nextByte() -> UInt8 {
            let byte = utf8[index]
            index = utf8.index(after: index)
            return byte
        }

        let r, g, b, a: CGFloat
        switch digitCount {
        case 3, 4:
            guard let rn = nibble(nextByte()),
                  let gn = nibble(nextByte()),
                  let bn = nibble(nextByte()) else { return nil }
            let an: UInt8
            if digitCount == 4 {
                guard let parsed = nibble(nextByte()) else { return nil }
                an = parsed
            } else {
                an = 0x0f
            }
            r = CGFloat(rn * 17) / 255.0
            g = CGFloat(gn * 17) / 255.0
            b = CGFloat(bn * 17) / 255.0
            a = CGFloat(an * 17) / 255.0
        case 6, 8:
            guard let rHi = nibble(nextByte()), let rLo = nibble(nextByte()),
                  let gHi = nibble(nextByte()), let gLo = nibble(nextByte()),
                  let bHi = nibble(nextByte()), let bLo = nibble(nextByte()) else { return nil }
            let aVal: UInt8
            if digitCount == 8 {
                guard let aHi = nibble(nextByte()), let aLo = nibble(nextByte()) else { return nil }
                aVal = (aHi << 4) | aLo
            } else {
                aVal = 0xff
            }
            r = CGFloat((rHi << 4) | rLo) / 255.0
            g = CGFloat((gHi << 4) | gLo) / 255.0
            b = CGFloat((bHi << 4) | bLo) / 255.0
            a = CGFloat(aVal) / 255.0
        default:
            return nil
        }

        self.init(srgbRed: r, green: g, blue: b, alpha: a)
    }
}
