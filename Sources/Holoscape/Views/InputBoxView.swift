import AppKit

@MainActor
protocol InputBoxViewDelegate: AnyObject {
    func inputBoxView(
        _ inputBox: InputBoxView,
        didSubmitText text: String,
        completion: @escaping @MainActor (Bool) -> Void
    )
    func inputBoxViewDidRequestPreviousHistory(_ inputBox: InputBoxView)
    func inputBoxViewDidRequestNextHistory(_ inputBox: InputBoxView)
    func inputBoxView(_ inputBox: InputBoxView, didChangeDraft text: String)
}

@MainActor
class InputBoxView: NSTextView {
    /// Hit-testing and drawing frame rects computed for one inline attachment pill.
    struct AttachmentBadgeLayout: Equatable {
        let match: TerminalFileInput.AttachedFileMatch
        let badgeRect: NSRect
        let thumbnailRect: NSRect?
        let closeRect: NSRect
    }

    private final class CachedThumbnail {
        let image: NSImage?
        init(_ image: NSImage?) {
            self.image = image
        }
    }

    weak var inputDelegate: InputBoxViewDelegate?
    private var isNavigatingHistory = false
    private var draftBeforeHistory: String?
    private var submissionGeneration: UInt = 0
    private var isSubmissionPending = false
    private var isInitialized = false
    private var isHandlingDidChangeText = false
    private let thumbnailCache = NSCache<NSString, CachedThumbnail>()
    private var badgeTrackingArea: NSTrackingArea?
    private(set) var badgeToolTipTags: [NSView.ToolTipTag] = []
    private var badgeToolTipStrings: [NSView.ToolTipTag: String] = [:]

    /// Skin context source. When nil, the view renders with the hardcoded
    /// the modern built-in Default constants — the standalone fallback path for
    /// XCUITest fixtures that don't build a full window controller.
    var skinContext: SkinContext? {
        didSet { refreshFromSkin() }
    }

    // Built-in Default constants used when no SkinContext is wired.
    // `skinContext == nil`; the skinned path produces the same values
    // because `SkinContext.builtInDefaults` seeds the same values.
    private static let fieldBg = NSColor(hex: "#182331")!
    private static let fieldText = NSColor.white
    private static let defaultPlaceholderColor = NSColor(hex: "#e7f2f8")!.withAlphaComponent(0.45)
    private static let dragHighlightColor = NSColor(hex: "#67d9ff")!
    private static let darkInk = NSColor(hex: "#10151d")!
    private static let defaultFont = NSFont.systemFont(ofSize: 14, weight: .regular)
    private static let badgeFont = NSFont.systemFont(ofSize: 11, weight: .medium)
    private static let truncatingBadgeParagraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        return style
    }()
    private static let defaultInset = NSSize(width: 12, height: 10)
    private static let attachmentStripInsetHeight: CGFloat = 36
    private static let badgeTopY: CGFloat = 6
    private static let badgeThumbnailSize: CGFloat = 18
    private static let defaultPlaceholderPrompt = "Message channel — Enter to send · Shift+Enter for newline · Drop or paste photos"

    var placeholderString: String = InputBoxView.defaultPlaceholderPrompt {
        didSet { needsDisplay = true }
    }
    private(set) var placeholderTextColor: NSColor = InputBoxView.defaultPlaceholderColor
    private(set) var placeholderFont: NSFont = InputBoxView.defaultFont
    private(set) var dragAccentColor: NSColor = InputBoxView.dragHighlightColor
    private(set) var pillFillColor: NSColor = InputBoxView.dragHighlightColor.withAlphaComponent(0.16)
    private(set) var pillBorderColor: NSColor = InputBoxView.dragHighlightColor.withAlphaComponent(0.55)
    private(set) var pillTextColor: NSColor = InputBoxView.fieldText
    private(set) var attachmentBadgeLayouts: [AttachmentBadgeLayout] = []
    private(set) var hoveredCloseBadgeIndex: Int? {
        didSet {
            if oldValue != hoveredCloseBadgeIndex {
                needsDisplay = true
            }
        }
    }
    private var overflowBadgeDisplay: (text: String, rect: NSRect, hiddenBadges: [TerminalFileInput.AttachedFileBadge])?
    private(set) var isDragTargetActive = false {
        didSet {
            if oldValue != isDragTargetActive {
                syncAttachmentLayout()
                needsDisplay = true
            }
        }
    }
    override var string: String {
        didSet { syncAttachmentLayout() }
    }
    /// Parsed attachment badges for all shell-quoted paths currently in the composer text.
    var attachedFileBadges: [TerminalFileInput.AttachedFileBadge] {
        TerminalFileInput.attachedFileBadges(in: string)
    }

    /// Updates the empty-state prompt to target `channelName`, or falls back to the generic prompt.
    func setPlaceholderChannelName(_ channelName: String?) {
        let trimmed = channelName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else {
            placeholderString = Self.defaultPlaceholderPrompt
            return
        }
        let target = trimmed.hasPrefix("#") ? trimmed : "#\(trimmed)"
        placeholderString = "Message \(target) — Enter to send · Shift+Enter for newline · Drop or paste photos"
    }

    private static var composerParagraphStyle: NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = 20
        paragraph.lineSpacing = 2
        return paragraph
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setup()
        setupSkinObserver()
    }

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
        setup()
        setupSkinObserver()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
        setupSkinObserver()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override var acceptsFirstResponder: Bool { true }
    var hasActiveMarkedText: Bool { hasMarkedText() }
    var draftForChannelSwitch: String {
        isNavigatingHistory ? (draftBeforeHistory ?? string) : string
    }

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        return result
    }

    override var isOpaque: Bool {
        drawsBackground && backgroundColor.alphaComponent >= 1.0
    }

    private func setup() {
        wantsLayer = true
        font = Self.defaultFont
        textContainerInset = Self.defaultInset
        defaultParagraphStyle = Self.composerParagraphStyle
        typingAttributes[.paragraphStyle] = Self.composerParagraphStyle
        backgroundColor = Self.fieldBg
        layer?.isOpaque = Self.fieldBg.alphaComponent >= 1.0
        textColor = Self.fieldText
        insertionPointColor = Self.fieldText
        isRichText = false
        allowsUndo = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false

        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        setAccessibilityIdentifier("input-box")
        registerForDraggedTypes(TerminalFileInput.readableTypes)
        thumbnailCache.countLimit = 24
        isInitialized = true
        syncAttachmentLayout()
    }

    private func setupSkinObserver() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(skinDidChange(_:)),
            name: .skinDidChange,
            object: nil
        )
    }

    @objc private func skinDidChange(_ note: Notification) {
        refreshFromSkin()
    }

    /// Re-resolve field background, text color, and insertion-point
    /// color from the current skin context. When the surface fill
    /// isn't a color (image/gradient), logs and falls back to the
    /// built-in constant so we never silently degrade.
    private func refreshFromSkin() {
        wantsLayer = true
        guard let ctx = skinContext else {
            backgroundColor = Self.fieldBg
            layer?.isOpaque = Self.fieldBg.alphaComponent >= 1.0
            textColor = Self.fieldText
            insertionPointColor = Self.fieldText
            font = Self.defaultFont
            placeholderTextColor = Self.defaultPlaceholderColor
            placeholderFont = Self.defaultFont
            resolvePillColors(
                background: Self.fieldBg,
                preferredText: Self.fieldText,
                accent: Self.dragHighlightColor
            )
            needsDisplay = true
            return
        }

        let container = ctx.currentState(for: .inputBoxContainer)
        let field = ctx.currentState(for: .inputBoxField)
        switch field.fill {
        case .color(let ns):
            backgroundColor = ns
        case .image, .gradient:
            NSLog("InputBoxView: non-color fill for '\(SurfaceKey.inputBoxField.rawValue)' not yet supported; falling back")
            backgroundColor = Self.fieldBg
        }
        textColor = field.text.color
        insertionPointColor = field.text.color
        // Amplify Task 13 — skin-defined font on the input field.
        // Nil means the manifest doesn't declare a font; preserve
        // whatever the init assigned.
        if let font = ctx.resolvedFont(for: .inputBoxField) {
            self.font = font
        }
        typingAttributes[.font] = font ?? Self.defaultFont
        typingAttributes[.paragraphStyle] = defaultParagraphStyle ?? Self.composerParagraphStyle

        let placeholder = ctx.currentState(for: .inputBoxPlaceholder)
        placeholderTextColor = placeholder.text.color
        placeholderFont = ctx.resolvedFont(for: .inputBoxPlaceholder) ?? font ?? Self.defaultFont
        let accentCandidate = [container.border?.color, field.border?.color]
            .compactMap { $0 }
            .first { $0.alphaComponent > 0.05 }
            ?? Self.dragHighlightColor
        resolvePillColors(
            background: backgroundColor,
            preferredText: field.text.color,
            accent: accentCandidate.withAlphaComponent(1.0)
        )

        // Amplify Task 15 — border/corner/shadow on the input field's
        // backing layer.
        if let layer = self.layer {
            layer.isOpaque = backgroundColor.alphaComponent >= 1.0
            ctx.applyBorderAndCorner(to: layer, from: field)
        }
        needsDisplay = true
    }

    private func resolvePillColors(background: NSColor, preferredText: NSColor, accent: NSColor) {
        let bgRGB = background.usingColorSpace(.sRGB) ?? Self.fieldBg
        let accentRGB = accent.usingColorSpace(.sRGB) ?? Self.dragHighlightColor
        let bgIsDark = Self.relativeLuminance(of: bgRGB) < 0.45

        dragAccentColor = accentRGB
        let glassBase = bgIsDark
            ? (bgRGB.blended(withFraction: 0.24, of: accentRGB) ?? bgRGB)
            : (bgRGB.blended(withFraction: 0.14, of: accentRGB) ?? bgRGB)
        pillFillColor = glassBase.withAlphaComponent(0.92)
        pillBorderColor = accentRGB.withAlphaComponent(bgIsDark ? 0.65 : 0.75)

        let preferredContrast = Self.contrastRatio(between: preferredText, and: glassBase)
        if preferredContrast >= 4.5 {
            pillTextColor = preferredText
        } else {
            let whiteContrast = Self.contrastRatio(between: .white, and: glassBase)
            let darkContrast = Self.contrastRatio(between: Self.darkInk, and: glassBase)
            pillTextColor = whiteContrast >= darkContrast ? .white : Self.darkInk
        }
    }

    private static func relativeLuminance(of color: NSColor) -> CGFloat {
        let srgb = color.usingColorSpace(.sRGB) ?? color
        func linearize(_ channel: CGFloat) -> CGFloat {
            channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(srgb.redComponent)
            + 0.7152 * linearize(srgb.greenComponent)
            + 0.0722 * linearize(srgb.blueComponent)
    }

    /// Computes the WCAG relative-luminance contrast ratio between two sRGB colors.
    static func contrastRatio(between first: NSColor, and second: NSColor) -> CGFloat {
        let l1 = relativeLuminance(of: first)
        let l2 = relativeLuminance(of: second)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        recomputeAttachmentBadgeLayouts()
    }

    override var intrinsicContentSize: NSSize {
        let lineHeight = Self.composerParagraphStyle.minimumLineHeight
        guard bounds.width > 0, let layoutManager, let textContainer else {
            return NSSize(
                width: NSView.noIntrinsicMetric,
                height: ceil(lineHeight + textContainerInset.height * 2)
            )
        }
        layoutManager.ensureLayout(for: textContainer)
        let usedHeight = max(lineHeight, layoutManager.usedRect(for: textContainer).height)
        return NSSize(
            width: NSView.noIntrinsicMetric,
            height: ceil(usedHeight + textContainerInset.height * 2)
        )
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        for layout in attachmentBadgeLayouts {
            addCursorRect(layout.badgeRect, cursor: .pointingHand)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = badgeTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        badgeTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        updateHoveredCloseBadge(with: event)
        super.mouseMoved(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        hoveredCloseBadgeIndex = nil
        super.mouseExited(with: event)
    }

    /// Returns a cached 48px thumbnail for `path`, decoding and caching nil/image results on miss.
    func cachedThumbnail(forPath path: String) -> NSImage? {
        let key = path as NSString
        if let cached = thumbnailCache.object(forKey: key) {
            return cached.image
        }
        let image = TerminalFileInput.thumbnailImage(forPath: path, maxPixelSize: 48)
        thumbnailCache.setObject(CachedThumbnail(image), forKey: key)
        return image
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        if string.isEmpty && !hasActiveMarkedText && !placeholderString.isEmpty {
            let linePadding = textContainer?.lineFragmentPadding ?? 5
            let origin = NSPoint(
                x: textContainerInset.width + linePadding,
                y: textContainerInset.height
            )
            let availableWidth = max(0, bounds.width - origin.x - textContainerInset.width)
            let availableHeight = max(0, bounds.height - origin.y - textContainerInset.height)
            let rect = NSRect(x: origin.x, y: origin.y, width: availableWidth, height: availableHeight)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: placeholderFont,
                .foregroundColor: placeholderTextColor,
                .paragraphStyle: defaultParagraphStyle ?? Self.composerParagraphStyle,
            ]
            (placeholderString as NSString).draw(in: rect, withAttributes: attributes)
        }

        drawAttachmentBadges()

        if isDragTargetActive {
            let highlightRect = bounds.insetBy(dx: 2, dy: 2)
            let highlightPath = NSBezierPath(roundedRect: highlightRect, xRadius: 8, yRadius: 8)
            dragAccentColor.withAlphaComponent(0.10).setFill()
            highlightPath.fill()
            dragAccentColor.withAlphaComponent(0.75).setStroke()
            highlightPath.lineWidth = 1.5
            highlightPath.stroke()
            let promptText = "Drop photo or file to attach"
            let promptSize = (promptText as NSString).size(withAttributes: badgeTextAttributes(color: pillTextColor))
            let promptWidth = min(max(48, ceil(promptSize.width) + 14), max(48, bounds.width * 0.45))
            let promptHeight = ceil(promptSize.height) + 6
            let promptRect = NSRect(
                x: max(bounds.minX + 8, bounds.maxX - 8 - promptWidth),
                y: Self.badgeTopY,
                width: promptWidth,
                height: promptHeight
            )
            let overlapsBadges = attachmentBadgeLayouts.last.map { $0.badgeRect.maxX + 8 > promptRect.minX } ?? false
            if !overlapsBadges {
                drawBadgeContainer(in: promptRect)
                let textRect = NSRect(
                    x: promptRect.minX + 7,
                    y: promptRect.minY + 3,
                    width: promptRect.width - 14,
                    height: ceil(promptSize.height)
                )
                (promptText as NSString).draw(in: textRect, withAttributes: badgeTextAttributes(color: pillTextColor))
            }
        }
    }

    private func badgeTextAttributes(color: NSColor, truncating: Bool = false) -> [NSAttributedString.Key: Any] {
        if truncating {
            return [
                .font: Self.badgeFont,
                .foregroundColor: color,
                .paragraphStyle: Self.truncatingBadgeParagraphStyle,
            ]
        }
        return [
            .font: Self.badgeFont,
            .foregroundColor: color,
        ]
    }

    private func syncAttachmentLayout() {
        guard isInitialized else { return }
        let matches = string.contains("'/")
            ? TerminalFileInput.attachedFileMatches(in: string)
            : []
        let hasTopStrip = !matches.isEmpty || isDragTargetActive
        let desiredInset = NSSize(
            width: Self.defaultInset.width,
            height: hasTopStrip ? Self.attachmentStripInsetHeight : Self.defaultInset.height
        )
        let insetChanged = textContainerInset != desiredInset
        if insetChanged {
            textContainerInset = desiredInset
        }
        recomputeAttachmentBadgeLayouts(for: matches)
        invalidateIntrinsicContentSize()
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        if insetChanged && !isHandlingDidChangeText {
            NotificationCenter.default.post(name: NSText.didChangeNotification, object: self)
        }
    }

    private func recomputeAttachmentBadgeLayouts(for precomputedMatches: [TerminalFileInput.AttachedFileMatch]? = nil) {
        let matches = precomputedMatches ?? (
            string.contains("'/")
                ? TerminalFileInput.attachedFileMatches(in: string)
                : []
        )
        guard !matches.isEmpty, bounds.width > 80 else {
            attachmentBadgeLayouts = []
            overflowBadgeDisplay = nil
            hoveredCloseBadgeIndex = nil
            rebuildAttachmentToolTips()
            return
        }

        let labelAttributes = badgeTextAttributes(color: pillTextColor, truncating: true)
        let closeAttributes = badgeTextAttributes(color: pillTextColor)
        let closeWidth = max(12, ceil(("×" as NSString).size(withAttributes: closeAttributes).width) + 6)
        let sampleHeight = ceil(("Ag" as NSString).size(withAttributes: labelAttributes).height)
        let pillHeight = max(Self.badgeThumbnailSize + 4, sampleHeight + 6)
        let maxSingleWidth = max(72, min(204, bounds.width - Self.defaultInset.width * 2))

        var x = bounds.minX + Self.defaultInset.width
        var layouts: [AttachmentBadgeLayout] = []
        for (index, match) in matches.enumerated() {
            let reserveForOverflow: CGFloat = index < matches.count - 1 ? 42 : 0
            let effectiveLimit = bounds.maxX - Self.defaultInset.width - reserveForOverflow
            let hasThumbnail = match.badge.isImage && cachedThumbnail(forPath: match.badge.path) != nil
            let titleText = hasThumbnail ? match.badge.fileName : match.badge.displayLabel
            let leadingWidth: CGFloat = hasThumbnail ? (4 + Self.badgeThumbnailSize + 5) : 8
            let labelSize = (titleText as NSString).size(withAttributes: labelAttributes)
            let naturalWidth = leadingWidth + ceil(labelSize.width) + 4 + closeWidth + 4
            let pillWidth = min(maxSingleWidth, max(56, naturalWidth))
            if !layouts.isEmpty && x + pillWidth > effectiveLimit {
                break
            }
            let clampedWidth = min(pillWidth, max(48, bounds.maxX - Self.defaultInset.width - x))
            let badgeRect = NSRect(x: x, y: Self.badgeTopY, width: clampedWidth, height: pillHeight)
            let thumbnailRect: NSRect? = hasThumbnail
                ? NSRect(
                    x: badgeRect.minX + 4,
                    y: badgeRect.midY - Self.badgeThumbnailSize / 2,
                    width: Self.badgeThumbnailSize,
                    height: Self.badgeThumbnailSize
                )
                : nil
            let closeRect = NSRect(
                x: max(badgeRect.minX, badgeRect.maxX - closeWidth - 4),
                y: badgeRect.minY,
                width: min(closeWidth + 4, badgeRect.width),
                height: pillHeight
            )
            layouts.append(
                AttachmentBadgeLayout(
                    match: match,
                    badgeRect: badgeRect,
                    thumbnailRect: thumbnailRect,
                    closeRect: closeRect
                )
            )
            x = badgeRect.maxX + 6
        }

        attachmentBadgeLayouts = layouts
        if let hovered = hoveredCloseBadgeIndex, !layouts.indices.contains(hovered) {
            hoveredCloseBadgeIndex = nil
        }
        let hiddenMatches = Array(matches.dropFirst(layouts.count))
        if !hiddenMatches.isEmpty {
            let overflowText = "+\(hiddenMatches.count)"
            let overflowSize = (overflowText as NSString).size(withAttributes: closeAttributes)
            let width = ceil(overflowSize.width) + 12
            if x + width <= bounds.maxX - Self.defaultInset.width {
                overflowBadgeDisplay = (
                    overflowText,
                    NSRect(x: x, y: Self.badgeTopY, width: width, height: pillHeight),
                    hiddenMatches.map(\.badge)
                )
            } else {
                overflowBadgeDisplay = nil
            }
        } else {
            overflowBadgeDisplay = nil
        }
        rebuildAttachmentToolTips()
    }

    private func rebuildAttachmentToolTips() {
        for tag in badgeToolTipTags {
            removeToolTip(tag)
        }
        badgeToolTipTags.removeAll()
        badgeToolTipStrings.removeAll()

        for layout in attachmentBadgeLayouts {
            let text = "\(layout.match.badge.fileName)\n\(layout.match.badge.path)\nClick × to remove"
            let tag = addToolTip(layout.badgeRect, owner: self, userData: nil)
            badgeToolTipTags.append(tag)
            badgeToolTipStrings[tag] = text
        }

        if let overflow = overflowBadgeDisplay, !overflow.hiddenBadges.isEmpty {
            let names = overflow.hiddenBadges.map(\.fileName).joined(separator: "\n")
            let text = "\(overflow.hiddenBadges.count) more attachment(s):\n\(names)"
            let tag = addToolTip(overflow.rect, owner: self, userData: nil)
            badgeToolTipTags.append(tag)
            badgeToolTipStrings[tag] = text
        }
    }

    /// Looks up the tooltip text registered for `tag` in `badgeToolTipTags`.
    func attachmentToolTip(for tag: NSView.ToolTipTag) -> String? {
        badgeToolTipStrings[tag]
    }

    @objc func view(
        _ view: NSView,
        stringForToolTip tag: NSView.ToolTipTag,
        point: NSPoint,
        userData data: UnsafeMutableRawPointer?
    ) -> String {
        badgeToolTipStrings[tag] ?? ""
    }

    private func drawAttachmentBadges() {
        guard !attachmentBadgeLayouts.isEmpty else { return }
        let baseColor = pillTextColor
        let labelAttributes = badgeTextAttributes(color: baseColor, truncating: true)
        let closeAttributes = badgeTextAttributes(color: baseColor.withAlphaComponent(0.75))
        let hoveredCloseAttributes = badgeTextAttributes(color: baseColor)

        for (index, layout) in attachmentBadgeLayouts.enumerated() {
            drawBadgeContainer(in: layout.badgeRect)
            let titleText: String
            let labelMinX: CGFloat
            if let thumbnailRect = layout.thumbnailRect,
               let thumbnail = cachedThumbnail(forPath: layout.match.badge.path) {
                drawThumbnail(thumbnail, in: thumbnailRect)
                titleText = layout.match.badge.fileName
                labelMinX = thumbnailRect.maxX + 5
            } else {
                titleText = layout.match.badge.displayLabel
                labelMinX = layout.badgeRect.minX + 8
            }

            let labelHeight = ceil((titleText as NSString).size(withAttributes: labelAttributes).height)
            let labelRect = NSRect(
                x: labelMinX,
                y: layout.badgeRect.midY - labelHeight / 2,
                width: max(0, layout.closeRect.minX - labelMinX - 2),
                height: labelHeight
            )
            (titleText as NSString).draw(in: labelRect, withAttributes: labelAttributes)

            let isHovered = hoveredCloseBadgeIndex == index
            if isHovered {
                let circleSize = min(layout.closeRect.width, layout.closeRect.height) - 4
                let circleRect = NSRect(
                    x: layout.closeRect.midX - circleSize / 2 - 1,
                    y: layout.closeRect.midY - circleSize / 2,
                    width: circleSize,
                    height: circleSize
                )
                dragAccentColor.withAlphaComponent(0.32).setFill()
                NSBezierPath(ovalIn: circleRect).fill()
            }

            let closeText = "×" as NSString
            let activeCloseAttributes = isHovered ? hoveredCloseAttributes : closeAttributes
            let closeSize = closeText.size(withAttributes: activeCloseAttributes)
            let closePoint = NSPoint(
                x: layout.closeRect.midX - closeSize.width / 2 - 1,
                y: layout.closeRect.midY - closeSize.height / 2
            )
            closeText.draw(at: closePoint, withAttributes: activeCloseAttributes)
        }

        if let overflow = overflowBadgeDisplay {
            drawBadgeContainer(in: overflow.rect)
            let size = (overflow.text as NSString).size(withAttributes: closeAttributes)
            (overflow.text as NSString).draw(
                at: NSPoint(x: overflow.rect.midX - size.width / 2, y: overflow.rect.midY - size.height / 2),
                withAttributes: closeAttributes
            )
        }
    }

    private func drawThumbnail(_ image: NSImage, in rect: NSRect) {
        let imageSize = image.size
        guard imageSize.width > 0, imageSize.height > 0 else { return }
        let scale = max(rect.width / imageSize.width, rect.height / imageSize.height)
        let scaledSize = NSSize(width: imageSize.width * scale, height: imageSize.height * scale)
        let drawRect = NSRect(
            x: rect.midX - scaledSize.width / 2,
            y: rect.midY - scaledSize.height / 2,
            width: scaledSize.width,
            height: scaledSize.height
        )
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).addClip()
        image.draw(
            in: drawRect,
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0,
            respectFlipped: true,
            hints: nil
        )
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawBadgeContainer(in rect: NSRect) {
        let path = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        pillFillColor.setFill()
        path.fill()
        pillBorderColor.setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    override func keyDown(with event: NSEvent) {
        let isSubmitKey = event.keyCode == 36 || event.keyCode == 76
        // Return confirms an active IME composition. Let AppKit commit marked
        // text before Holoscape considers Return a submit gesture.
        if isSubmitKey && hasActiveMarkedText {
            super.keyDown(with: event)
            return
        }

        // Enter key — send input
        if isSubmitKey && !event.modifierFlags.contains(.shift) {
            let text = string
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            guard !isSubmissionPending, let inputDelegate else { return }
            isSubmissionPending = true
            submissionGeneration &+= 1
            let generation = submissionGeneration
            inputDelegate.inputBoxView(self, didSubmitText: text) { [weak self] succeeded in
                guard let self else { return }
                self.isSubmissionPending = false
                guard succeeded,
                      self.submissionGeneration == generation,
                      self.string == text else { return }
                self.replaceComposerText("")
                self.isNavigatingHistory = false
                self.draftBeforeHistory = nil
                // Force layout recalculation so the height constraint updates.
                self.didChangeText()
            }
            return
        }

        // History is only requested at the first/last logical boundary. This
        // leaves ordinary caret movement intact for multiline drafts.
        if event.keyCode == 126 && (isNavigatingHistory || isAtFirstLogicalBoundary) {
            if !isNavigatingHistory { draftBeforeHistory = string }
            inputDelegate?.inputBoxViewDidRequestPreviousHistory(self)
            return
        }

        if event.keyCode == 125 && (isNavigatingHistory || isAtLastLogicalBoundary) {
            inputDelegate?.inputBoxViewDidRequestNextHistory(self)
            return
        }

        if event.keyCode == 53 && isNavigatingHistory {
            restoreDraftAfterHistory()
            return
        }

        isNavigatingHistory = false
        super.keyDown(with: event)
    }

    func setHistoryText(_ text: String) {
        replaceComposerText(text)
        isNavigatingHistory = !text.isEmpty
    }

    func restoreDraftAfterHistory() {
        guard isNavigatingHistory else { return }
        replaceComposerText(draftBeforeHistory ?? "")
        isNavigatingHistory = false
        draftBeforeHistory = nil
        didChangeText()
    }

    func exitHistoryNavigation() {
        isNavigatingHistory = false
        draftBeforeHistory = nil
    }

    func replaceComposerText(_ text: String) {
        submissionGeneration &+= 1
        isSubmissionPending = false
        undoManager?.removeAllActions()
        string = text
        setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        undoManager?.removeAllActions()
        needsDisplay = true
    }

    override func didChangeText() {
        isHandlingDidChangeText = true
        syncAttachmentLayout()
        super.didChangeText()
        isHandlingDidChangeText = false
        needsDisplay = true
        inputDelegate?.inputBoxView(self, didChangeDraft: string)
    }

    private func localPoint(for event: NSEvent) -> NSPoint {
        (window == nil && event.window == nil)
            ? event.locationInWindow
            : convert(event.locationInWindow, from: nil)
    }

    private func updateHoveredCloseBadge(with event: NSEvent) {
        guard isEditable, !attachmentBadgeLayouts.isEmpty else {
            hoveredCloseBadgeIndex = nil
            return
        }
        let point = localPoint(for: event)
        hoveredCloseBadgeIndex = attachmentBadgeLayouts.firstIndex {
            $0.closeRect.contains(point)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = localPoint(for: event)
        if isEditable, let hit = attachmentBadgeLayouts.first(where: { $0.badgeRect.contains(point) }) {
            hoveredCloseBadgeIndex = nil
            removeAttachment(hit.match)
            return
        }
        super.mouseDown(with: event)
    }

    /// Removes the shell-quoted attachment token represented by `match` and cleans adjacent horizontal whitespace.
    @discardableResult
    func removeAttachment(_ match: TerminalFileInput.AttachedFileMatch) -> Bool {
        guard isEditable,
              let editRange = TerminalFileInput.removalRange(forAttachmentAt: match.range, in: string) else {
            return false
        }
        let nextCaret = max(0, min(editRange.location, (string as NSString).length - editRange.length))
        guard shouldChangeText(in: editRange, replacementString: ""), let textStorage else {
            return false
        }
        textStorage.beginEditing()
        textStorage.replaceCharacters(in: editRange, with: "")
        textStorage.endEditing()
        didChangeText()
        setSelectedRange(NSRange(location: nextCaret, length: 0))
        return true
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let canAccept = TerminalFileInput.canAccept(from: sender.draggingPasteboard)
        isDragTargetActive = canAccept
        return canAccept ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let canAccept = TerminalFileInput.canAccept(from: sender.draggingPasteboard)
        isDragTargetActive = canAccept
        return canAccept ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDragTargetActive = false
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        isDragTargetActive = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDragTargetActive = false
        return insertFileInput(from: sender.draggingPasteboard)
    }

    @objc override func paste(_ sender: Any?) {
        if insertFileInput(from: .general) { return }
        super.paste(sender)
    }

    /// Reads file URLs or bitmap image payloads from `pasteboard` and inserts padded shell paths.
    @discardableResult
    func insertFileInput(from pasteboard: NSPasteboard) -> Bool {
        do {
            guard let text = try TerminalFileInput.inputText(from: pasteboard) else { return false }
            let range = selectedRange()
            let padded = TerminalFileInput.paddedInsertionText(
                text,
                in: string,
                replacementRange: range
            )
            insertText(padded, replacementRange: range)
            return true
        } catch {
            NSLog("InputBoxView: failed to persist pasted image: \(error)")
            NSSound.beep()
            return false
        }
    }

    private var isAtFirstLogicalBoundary: Bool {
        guard selectedRange.length == 0 else { return false }
        return selectedRange.location == 0
    }

    private var isAtLastLogicalBoundary: Bool {
        guard selectedRange.length == 0 else { return false }
        return selectedRange.location == (string as NSString).length
    }
}
