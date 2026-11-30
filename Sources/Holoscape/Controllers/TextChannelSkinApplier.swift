import AppKit

/// Shared visual styling, text-view construction, and line utilities for text-only
/// channels (`GroupChatChannelController`, `MCPChannelController`, and
/// `BridgeChannelController`).
@MainActor
enum TextChannelSkinApplier {
    /// Semantic role attached to runs in structured transcripts (`GroupChatChannelController`)
    /// so skin and appearance re-applications can update typography and base body foreground
    /// without flattening header/body font ratios or sender/code colors.
    enum TranscriptRunRole: String {
        case header
        case body
        case inlineCode
        case codeLanguage
        case codeBlock
    }

    @MainActor
    struct DerivedChatFonts {
        let body: NSFont
        let header: NSFont
        let code: NSFont

        init(baseBodyFont: NSFont?) {
            let body = baseBodyFont ?? TextChannelSkinApplier.defaultFont
            let headerSize = max(9, body.pointSize - 2)
            let header = NSFont(name: body.fontName, size: headerSize)
                ?? NSFont.monospacedSystemFont(ofSize: headerSize, weight: .semibold)
            let code = body.fontDescriptor.symbolicTraits.contains(.monoSpace)
                ? body
                : NSFont.monospacedSystemFont(ofSize: body.pointSize, weight: .regular)
            self.body = body
            self.header = header
            self.code = code
        }
    }

    struct AppliedStyle {
        let font: NSFont
        let textColor: NSColor
        let hasCustomTextColor: Bool
    }

    static let transcriptRoleKey = NSAttributedString.Key("HoloscapeTranscriptRunRole")
    static let defaultBackgroundColor = NSColor(hex: "#10151d")!
    static let defaultTextColor = NSColor(hex: "#e7f2f8")!
    static let defaultFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "h:mm a"
        return formatter
    }()

    /// Builds a read-only, selectable `NSTextView` inside a clear `NSScrollView`
    /// wired in the required order (clear scroll view, attach `documentView`,
    /// then apply initial defaults).
    static func makeScrollableTextView(
        frame: NSRect = NSRect(x: 0, y: 0, width: 800, height: 600)
    ) -> (scrollView: NSScrollView, textView: NSTextView) {
        let scrollView = NSScrollView(frame: frame)
        scrollView.hasVerticalScroller = true
        scrollView.autoresizingMask = [.width, .height]
        clearScrollViewBackground(scrollView)

        let textView = NSTextView(frame: scrollView.contentView.bounds)
        textView.isEditable = false
        textView.isSelectable = true
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true

        scrollView.documentView = textView
        apply(to: textView, skinContext: nil)
        return (scrollView, textView)
    }

    /// Formats a timestamp for inline chat and transcript lines (`h:mm a`).
    static func formatTime(_ date: Date) -> String {
        timeFormatter.string(from: date)
    }

    /// Returns the trailing `count` newline-separated lines from `textView`.
    static func lastLines(_ count: Int, from textView: NSTextView) -> [String] {
        let lines = textView.string.components(separatedBy: "\n")
        return Array(lines.suffix(count))
    }

    /// Appends a single plain transcript line styled with `textView`'s active font
    /// and foreground color, then scrolls to the bottom.
    static func appendPlainLine(_ text: String, to textView: NSTextView) {
        let attributed = NSAttributedString(
            string: text + "\n",
            attributes: [
                .font: textView.font ?? defaultFont,
                .foregroundColor: textView.textColor ?? defaultTextColor,
            ]
        )
        textView.textStorage?.append(attributed)
        textView.scrollToEndOfDocument(nil)
    }

    /// Configures `scrollView` and its clip view to stay non-opaque so
    /// translucent `NSTextView` backgrounds composite cleanly over parent
    /// window/island surfaces instead of showing an opaque AppKit scroller backing.
    static func clearScrollViewBackground(_ scrollView: NSScrollView) {
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.contentView.drawsBackground = false
        scrollView.wantsLayer = true
        scrollView.layer?.isOpaque = false
        scrollView.contentView.wantsLayer = true
        scrollView.contentView.layer?.isOpaque = false
    }

    /// Synchronizes any pre-existing message turn background fills inside `attributed`
    /// to match `alpha` while keeping foreground text and accents opaque.
    static func applyBackgroundAlpha(_ alpha: CGFloat, to attributed: NSMutableAttributedString) {
        guard attributed.length > 0 else { return }
        let fullRange = NSRange(location: 0, length: attributed.length)
        attributed.beginEditing()
        defer { attributed.endEditing() }
        attributed.enumerateAttribute(.backgroundColor, in: fullRange, options: []) { value, range, _ in
            guard let color = value as? NSColor else { return }
            attributed.addAttribute(.backgroundColor, value: color.withAlphaComponent(alpha), range: range)
        }
    }

    /// Applies `skinContext` and `appearance` background/text colors and font
    /// to a text channel's `NSTextView`, preserving structured role attributes
    /// when present while cascading onto plain transcripts.
    @discardableResult
    static func apply(
        to textView: NSTextView,
        skinContext: SkinContext?,
        appearance: AppearanceConfig? = nil
    ) -> AppliedStyle {
        if let scrollView = textView.enclosingScrollView {
            clearScrollViewBackground(scrollView)
        }

        let defaultSurface = SkinContext.defaultSurface(for: .windowBackground)
        let surface = skinContext?.currentState(for: .windowBackground) ?? defaultSurface
        let appearanceColors = appearance.map { HoloscapeTerminalView.resolvedColors(from: $0) }

        let hasCustomFill: Bool
        switch surface.fill {
        case .color(let color):
            if case .color(let defaultColor) = defaultSurface.fill {
                hasCustomFill = color != defaultColor
            } else {
                hasCustomFill = true
            }
        case .image, .gradient:
            hasCustomFill = true
        }

        let resolvedBackground: NSColor
        if hasCustomFill {
            switch surface.fill {
            case .color(let color):
                if let t = appearance?.transparency, t < 1.0 {
                    let clamped = CGFloat(max(0.0, min(1.0, t)))
                    resolvedBackground = color.withAlphaComponent(color.alphaComponent * clamped)
                } else {
                    resolvedBackground = color
                }
            case .gradient(_, let stops):
                if let bg = appearanceColors?.background {
                    resolvedBackground = bg
                } else if let topStop = stops.min(by: { $0.offset < $1.offset }),
                          let stopColor = NSColor(hex: topStop.color) {
                    resolvedBackground = stopColor
                } else {
                    resolvedBackground = defaultBackgroundColor
                }
            case .image:
                resolvedBackground = appearanceColors?.background ?? defaultBackgroundColor
            }
        } else if let bg = appearanceColors?.background {
            resolvedBackground = bg
        } else {
            resolvedBackground = defaultBackgroundColor
        }

        let resolvedTextColor: NSColor
        let hasCustomTextColor: Bool
        if surface.text.color != defaultSurface.text.color {
            resolvedTextColor = surface.text.color
            hasCustomTextColor = true
        } else if let fg = appearanceColors?.foreground {
            resolvedTextColor = fg
            hasCustomTextColor = true
        } else {
            resolvedTextColor = surface.text.color
            hasCustomTextColor = false
        }

        let appearanceFont = appearance.map {
            HoloscapeTerminalView.resolveMonospaceFont(family: $0.fontFamily, size: $0.fontSize)
        }
        let resolvedFont = skinContext?.resolvedFont(for: .windowBackground) ?? appearanceFont ?? defaultFont

        textView.drawsBackground = true
        textView.backgroundColor = resolvedBackground
        textView.wantsLayer = true
        textView.layer?.isOpaque = resolvedBackground.alphaComponent >= 1.0

        if let storage = textView.textStorage, storage.length > 0 {
            if hasTaggedTranscriptRoles(in: storage) {
                // Avoid textView.font / textView.textColor setters here because AppKit
                // rewrites attributes across all existing runs in textStorage.
                textView.typingAttributes[.font] = resolvedFont
                textView.typingAttributes[.foregroundColor] = resolvedTextColor
                updateStructuredTranscript(
                    in: storage,
                    backgroundAlpha: resolvedBackground.alphaComponent,
                    bodyFont: resolvedFont,
                    bodyTextColor: resolvedTextColor
                )
                return AppliedStyle(font: resolvedFont, textColor: resolvedTextColor, hasCustomTextColor: hasCustomTextColor)
            }
            applyBackgroundAlpha(resolvedBackground.alphaComponent, to: storage)
        }

        textView.textColor = resolvedTextColor
        textView.font = resolvedFont
        return AppliedStyle(font: resolvedFont, textColor: resolvedTextColor, hasCustomTextColor: hasCustomTextColor)
    }

    /// Resolves a readable foreground color over a chat card background, keeping
    /// `preferred` only when it achieves WCAG AA contrast (`>= 4.5:1`) against
    /// the card's opaque fill and otherwise falling back to `fallback`.
    static func readableBodyForeground(
        preferred: NSColor?,
        against background: NSColor,
        fallback: NSColor
    ) -> NSColor {
        guard let preferred else { return fallback }
        let opaqueBackground = background.withAlphaComponent(1.0)
        return contrastRatio(between: preferred, and: opaqueBackground) >= 4.5 ? preferred : fallback
    }

    private static func relativeLuminance(of color: NSColor) -> CGFloat {
        let srgb = color.usingColorSpace(.sRGB) ?? color
        func linear(_ component: CGFloat) -> CGFloat {
            let c = min(max(component, 0), 1)
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(srgb.redComponent)
            + 0.7152 * linear(srgb.greenComponent)
            + 0.0722 * linear(srgb.blueComponent)
    }

    private static func contrastRatio(between first: NSColor, and second: NSColor) -> CGFloat {
        let l1 = relativeLuminance(of: first)
        let l2 = relativeLuminance(of: second)
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    private static func hasTaggedTranscriptRoles(in storage: NSTextStorage) -> Bool {
        var found = false
        let fullRange = NSRange(location: 0, length: storage.length)
        storage.enumerateAttribute(transcriptRoleKey, in: fullRange, options: []) { value, _, stop in
            if value != nil {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    private static func updateStructuredTranscript(
        in storage: NSTextStorage,
        backgroundAlpha: CGFloat,
        bodyFont: NSFont,
        bodyTextColor: NSColor
    ) {
        let fullRange = NSRange(location: 0, length: storage.length)
        let chatFonts = DerivedChatFonts(baseBodyFont: bodyFont)
        let readableLightFallback = NSColor(calibratedWhite: 0.94, alpha: 1.0)
        storage.beginEditing()
        defer { storage.endEditing() }

        applyBackgroundAlpha(backgroundAlpha, to: storage)
        storage.enumerateAttributes(in: fullRange, options: []) { attributes, range, _ in
            guard let raw = attributes[transcriptRoleKey] as? String,
                  let role = TranscriptRunRole(rawValue: raw) else {
                storage.addAttributes([.font: bodyFont, .foregroundColor: bodyTextColor], range: range)
                return
            }
            switch role {
            case .header, .codeLanguage:
                storage.addAttribute(.font, value: chatFonts.header, range: range)
            case .body:
                let runBg = attributes[.backgroundColor] as? NSColor ?? defaultBackgroundColor
                let resolvedBodyFg = readableBodyForeground(
                    preferred: bodyTextColor,
                    against: runBg,
                    fallback: readableLightFallback
                )
                storage.addAttributes([.font: chatFonts.body, .foregroundColor: resolvedBodyFg], range: range)
            case .inlineCode, .codeBlock:
                storage.addAttribute(.font, value: chatFonts.code, range: range)
            }
        }
    }
}
