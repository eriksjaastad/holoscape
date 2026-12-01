import AppKit
import SwiftTerm

/// Subclass of LocalProcessTerminalView that preserves text selection during output
/// and notifies when new output arrives (for unread tab indicators).
///
/// Input method editor (IME), dictation, and marked-text composition are intentionally
/// inherited from SwiftTerm's `TerminalView`/`LocalProcessTerminalView` NSTextInputClient
/// implementation. Keep terminal input flowing through SwiftTerm's AppKit text-input
/// path (`interpretKeyEvents`, `insertText`, `setMarkedText`) so committed IME text is
/// sent as typed input and broker-backed tabs do not bypass composition handling.
@MainActor
open class HoloscapeTerminalView: LocalProcessTerminalView, TerminalProcess {

    /// Called when the terminal receives new output. Set by the channel controller.
    var onOutput: (() -> Void)?
    var onUserInput: ((ArraySlice<UInt8>) -> Void)?
    var onAlternateScreenChanged: ((Bool) -> Void)? {
        didSet { configureAlternateScreenMonitoring() }
    }
    private var lastReportedAlternateScreenState = false
    private var alternateScreenMonitor: Timer?
    private var didInstallCustomPalette = false
    private(set) var installedAnsiColorsForTesting: [NSColor] = []

    var terminalContentView: NSView { self }
    var currentGridSize: TerminalGridSize {
        TerminalGridSize(columns: terminal.cols, rows: terminal.rows)
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        notifyUpdateChanges = true
        configureAccessibility()
    }

    init(frame: CGRect, options: TerminalOptions) {
        super.init(frame: frame, options: options)
        notifyUpdateChanges = true
        configureAccessibility()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        notifyUpdateChanges = true
        configureAccessibility()
    }

    private func configureAccessibility() {
        setAccessibilityIdentifier("terminal-view")
        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        registerForDraggedTypes(TerminalFileInput.readableTypes)
    }

    open override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        TerminalFileInput.canAccept(from: sender.draggingPasteboard) ? .copy : []
    }

    open override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        insertFileInput(from: sender.draggingPasteboard)
    }

    @objc open override func paste(_ sender: Any) {
        if insertFileInput(from: .general) {
            return
        }
        super.paste(sender)
    }

    @discardableResult
    func insertFileInput(from pasteboard: NSPasteboard) -> Bool {
        do {
            guard let text = try TerminalFileInput.inputText(from: pasteboard) else {
                return false
            }
            sendPastedText(text)
            return true
        } catch {
            NSLog("HoloscapeTerminalView: failed to persist pasted image: \(error)")
            NSSound.beep()
            return false
        }
    }

    private func sendPastedText(_ text: String) {
        var bytes = Array(text.utf8)
        if terminal.bracketedPasteMode {
            bytes = Array("\u{1B}[200~".utf8) + bytes + Array("\u{1B}[201~".utf8)
        }
        send(source: self, data: bytes[...])
    }

    open override func linefeed(source: Terminal) {
        if terminal.mouseMode != .off {
            selectNone()
        }
    }

    open override func rangeChanged(source: TerminalView, startY: Int, endY: Int) {
        let isAlternate = terminal.isCurrentBufferAlternate
        if isAlternate != lastReportedAlternateScreenState {
            lastReportedAlternateScreenState = isAlternate
            onAlternateScreenChanged?(isAlternate)
        }
        onOutput?()
    }

    var isAlternateScreenActive: Bool {
        terminal.isCurrentBufferAlternate
    }

    private func configureAlternateScreenMonitoring() {
        alternateScreenMonitor?.invalidate()
        alternateScreenMonitor = nil
        guard onAlternateScreenChanged != nil else { return }

        lastReportedAlternateScreenState = terminal.isCurrentBufferAlternate
        let timer = Timer(
            timeInterval: 0.025,
            target: self,
            selector: #selector(pollAlternateScreenState(_:)),
            userInfo: nil,
            repeats: true
        )
        alternateScreenMonitor = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func pollAlternateScreenState(_ timer: Timer) {
        reportAlternateScreenChangeIfNeeded()
    }

    private func reportAlternateScreenChangeIfNeeded() {
        let isAlternate = terminal.isCurrentBufferAlternate
        guard isAlternate != lastReportedAlternateScreenState else { return }
        lastReportedAlternateScreenState = isAlternate
        onAlternateScreenChanged?(isAlternate)
    }

    open override func send(source: TerminalView, data: ArraySlice<UInt8>) {
        onUserInput?(data)
        super.send(source: source, data: data)
    }

    open override func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        if MarkdownDocumentReaderController.openIfMarkdown(link: link) {
            return
        }
        super.requestOpenLink(source: source, link: link, params: params)
    }

    open override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        guard let markdownLink = markdownLinkForContextMenu(event: event) else {
            return menu.items.isEmpty ? nil : menu
        }

        if !menu.items.isEmpty {
            menu.addItem(.separator())
        }
        let item = NSMenuItem(
            title: "Open in Holoscape Reader",
            action: #selector(openMarkdownLinkFromContextMenu(_:)),
            keyEquivalent: ""
        )
        item.target = self
        item.representedObject = markdownLink
        menu.addItem(item)
        return menu
    }

    @objc private func openMarkdownLinkFromContextMenu(_ sender: NSMenuItem) {
        guard let link = sender.representedObject as? String else { return }
        _ = MarkdownDocumentReaderController.openIfMarkdown(link: link)
    }

    func markdownLinkForContextMenu(atBufferPosition position: Position) -> String? {
        guard let link = terminal.link(at: .buffer(position), mode: .explicitAndImplicit),
              MarkdownDocumentReaderController.markdownFileURL(from: link) != nil else {
            return nil
        }
        return link
    }

    private func markdownLinkForContextMenu(event: NSEvent) -> String? {
        guard terminal.cols > 0, terminal.rows > 0, bounds.width > 0, bounds.height > 0 else {
            return nil
        }
        let point = convert(event.locationInWindow, from: nil)
        let col = min(max(0, Int(point.x / (bounds.width / CGFloat(terminal.cols)))), terminal.cols - 1)
        let visibleRow = min(max(0, Int((bounds.height - point.y) / (bounds.height / CGFloat(terminal.rows)))), terminal.rows - 1)
        let bufferRow = visibleRow + terminal.buffer.yDisp
        return markdownLinkForContextMenu(atBufferPosition: Position(col: col, row: bufferRow))
    }

    func setOutputHandler(_ handler: (() -> Void)?) {
        onOutput = handler
    }

    func setUserInputHandler(_ handler: ((ArraySlice<UInt8>) -> Void)?) {
        onUserInput = handler
    }

    private static let defaultDarkAnsiColors: [NSColor] = ColorTheme.dark.ansiColors.compactMap { NSColor(hex: $0) }

    /// Optional active skin context. When `window.background` has a custom
    /// color surface fill (for example an 8-digit translucent hex), it applies
    /// to the terminal surface even when the legacy manifest also declared an
    /// opaque `windowBackground`; gradient and default surfaces continue using
    /// `AppearanceConfig` so `Default` and `MercuryDeck` stay unchanged.
    var skinContext: SkinContext? {
        get { skinContextStorage }
        set {
            skinContextStorage = newValue
            applyResolvedColors()
        }
    }

    private var skinContextStorage: SkinContext?
    private var currentAppearanceConfig: AppearanceConfig?
    private var baselineBackgroundColor: NSColor?
    private var lastAppliedBackgroundColor: NSColor?
    private var lastAppliedForegroundColor: NSColor?
    private var lastAppliedAnsiPalette: [NSColor]?
    private var hasAppliedPresentation = false

    open override var isOpaque: Bool {
        nativeBackgroundColor.alphaComponent >= 1.0
    }

    func applyAppearance(_ config: AppearanceConfig) {
        currentAppearanceConfig = config
        applyResolvedColors()
    }

    /// Applies skin context and appearance config in a single consolidated terminal color/font pass.
    func applyPresentation(skinContext: SkinContext?, appearance: AppearanceConfig) {
        skinContextStorage = skinContext
        currentAppearanceConfig = appearance
        applyResolvedColors()
    }

    private func applyResolvedColors() {
        if baselineBackgroundColor == nil {
            baselineBackgroundColor = nativeBackgroundColor
        }
        let resolved = currentAppearanceConfig.map { Self.resolvedColors(from: $0) }
        var didChangeVisualState = !hasAppliedPresentation

        if let config = currentAppearanceConfig {
            let nextFont = Self.resolveMonospaceFont(family: config.fontFamily, size: config.fontSize)
            if font != nextFont {
                font = nextFont
                didChangeVisualState = true
            }
        }
        if let bg = resolveBackgroundColor(appearanceBackground: resolved?.background, transparency: currentAppearanceConfig?.transparency) ?? baselineBackgroundColor {
            if !hasAppliedPresentation || lastAppliedBackgroundColor != bg {
                wantsLayer = true
                nativeBackgroundColor = bg
                layer?.isOpaque = bg.alphaComponent >= 1.0
                lastAppliedBackgroundColor = bg
                didChangeVisualState = true
            }
        }
        if let fg = resolved?.foreground, !hasAppliedPresentation || lastAppliedForegroundColor != fg {
            nativeForegroundColor = fg
            lastAppliedForegroundColor = fg
            didChangeVisualState = true
        }
        if let palette = resolved?.ansiPalette {
            if !hasAppliedPresentation || lastAppliedAnsiPalette != palette {
                installColors(palette.map { SwiftTerm.Color(nsColor: $0) })
                installedAnsiColorsForTesting = palette
                lastAppliedAnsiPalette = palette
                didInstallCustomPalette = true
                didChangeVisualState = true
            }
        } else if didInstallCustomPalette {
            let fallback = Self.defaultDarkAnsiColors
            if fallback.count == 16 {
                installColors(fallback.map { SwiftTerm.Color(nsColor: $0) })
                installedAnsiColorsForTesting = fallback
                lastAppliedAnsiPalette = fallback
            }
            didInstallCustomPalette = false
            didChangeVisualState = true
        }
        hasAppliedPresentation = true
        guard didChangeVisualState else { return }
        // Always poke backgroundOpacity so SwiftTerm runs colorsChanged()
        // to invalidate cached cell/glyph backgrounds and sync layer opacity
        // even when a custom ANSI palette is installed.
        backgroundOpacity = backgroundOpacity
        needsDisplay = true
    }

    private func resolveBackgroundColor(
        appearanceBackground: NSColor?,
        transparency: Double?
    ) -> NSColor? {
        if let ctx = skinContext {
            let defaultSurface = SkinContext.defaultSurface(for: .windowBackground)
            let surface = ctx.currentState(for: .windowBackground)
            switch surface.fill {
            case .color(let color):
                let hasCustomColor: Bool
                if case .color(let defaultColor) = defaultSurface.fill {
                    hasCustomColor = color != defaultColor
                } else {
                    hasCustomColor = true
                }
                if hasCustomColor {
                    if let t = transparency, t < 1.0 {
                        let clamped = CGFloat(max(0.0, min(1.0, t)))
                        return color.withAlphaComponent(color.alphaComponent * clamped)
                    }
                    return color
                }
            case .gradient(_, let stops):
                if let appearanceBackground {
                    return appearanceBackground
                }
                if let topStop = stops.min(by: { $0.offset < $1.offset }),
                   let stopColor = NSColor(hex: topStop.color) {
                    return stopColor
                }
            case .image:
                break
            }
        }
        return appearanceBackground
    }

    static func resolveMonospaceFont(family: String, size: Double) -> NSFont {
        let clampedSize = CGFloat(max(8.0, min(size, 72.0)))
        let trimmed = family.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            if trimmed.caseInsensitiveCompare("SF Mono") == .orderedSame {
                return NSFont(name: "SFMono-Regular", size: clampedSize)
                    ?? NSFont.monospacedSystemFont(ofSize: clampedSize, weight: .regular)
            }
            if let named = NSFont(name: trimmed, size: clampedSize) {
                return named
            }
            if let familyFont = NSFontManager.shared.font(
                withFamily: trimmed,
                traits: [],
                weight: 5,
                size: clampedSize
            ) {
                return familyFont
            }
        }
        return NSFont.monospacedSystemFont(ofSize: clampedSize, weight: .regular)
    }

    static func resolvedColors(
        from config: AppearanceConfig
    ) -> (background: NSColor?, foreground: NSColor?, ansiPalette: [NSColor]?) {
        let theme = config.themeName.flatMap { ColorTheme.named($0) }

        let bgHex: String
        if config.backgroundColor != AppearanceConfig.default.backgroundColor {
            bgHex = config.backgroundColor
        } else if let overrideBg = config.themeOverrides?["background"] ?? config.themeOverrides?["backgroundColor"] {
            bgHex = overrideBg
        } else if let theme {
            bgHex = theme.background
        } else {
            bgHex = config.backgroundColor
        }
        let background = NSColor(hex: bgHex)

        let fgHex = config.themeOverrides?["foreground"]
            ?? config.ansiColors?["foreground"]
            ?? theme?.foreground
            ?? ColorTheme.dark.foreground
        let foreground = NSColor(hex: fgHex)

        let hasAnsiOverrides = ColorTheme.ansiColorKeys.contains {
            config.themeOverrides?[$0] != nil || config.ansiColors?[$0] != nil
        }
        let ansiPalette: [NSColor]?
        if theme != nil || hasAnsiOverrides {
            let fallbackTheme = theme ?? ColorTheme.dark
            var colors: [NSColor] = []
            colors.reserveCapacity(ColorTheme.ansiColorKeys.count)
            for (index, key) in ColorTheme.ansiColorKeys.enumerated() {
                let hex = config.themeOverrides?[key]
                    ?? config.ansiColors?[key]
                    ?? fallbackTheme.ansiColors[index]
                guard let color = NSColor(hex: hex) else {
                    colors.removeAll()
                    break
                }
                colors.append(color)
            }
            ansiPalette = colors.count == ColorTheme.ansiColorKeys.count ? colors : nil
        } else {
            ansiPalette = nil
        }

        return (background: background, foreground: foreground, ansiPalette: ansiPalette)
    }

    func lastLines(_ count: Int) -> [String] {
        // SwiftTerm's getText(start:end:) uses buffer-absolute row indexing.
        // Read from row 0 up to the bottom of the visible area — getText
        // returns empty for rows beyond the cursor, so this is safe even when
        // the buffer has fewer lines than `count`. We take the last `count`
        // lines from the result via .suffix().
        let bottomRow = terminal.buffer.yDisp + terminal.rows - 1
        let text = terminal.getText(
            start: Position(col: 0, row: 0),
            end: Position(col: terminal.cols - 1, row: bottomRow)
        )
        let lines = text.components(separatedBy: "\n")
        return Array(lines.suffix(count))
    }

    /// Returns all retained normal-buffer text, independent of viewport scroll.
    func retainedBufferText() -> String {
        guard terminal.cols > 0, terminal.bufferLine(atRow: 0) != nil else {
            return ""
        }

        var lastRow = 0
        while terminal.bufferLine(atRow: lastRow + 1) != nil {
            lastRow += 1
        }
        return terminal.getText(
            start: Position(col: 0, row: 0),
            end: Position(col: terminal.cols - 1, row: lastRow)
        )
    }
}
