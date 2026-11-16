import AppKit

/// Shared visual styling, text-view construction, and line utilities for text-only
/// channels (`GroupChatChannelController`, `MCPChannelController`, and
/// `BridgeChannelController`).
@MainActor
enum TextChannelSkinApplier {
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
    /// to a text channel's `NSTextView`, keeping enclosing scroll views clear.
    static func apply(
        to textView: NSTextView,
        skinContext: SkinContext?,
        appearance: AppearanceConfig? = nil
    ) {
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

        textView.drawsBackground = true
        textView.backgroundColor = resolvedBackground
        textView.wantsLayer = true
        textView.layer?.isOpaque = resolvedBackground.alphaComponent >= 1.0
        if let storage = textView.textStorage, storage.length > 0 {
            applyBackgroundAlpha(resolvedBackground.alphaComponent, to: storage)
        }

        if surface.text.color != defaultSurface.text.color {
            textView.textColor = surface.text.color
        } else if let fg = appearanceColors?.foreground {
            textView.textColor = fg
        } else {
            textView.textColor = surface.text.color
        }

        let appearanceFont = appearance.map {
            HoloscapeTerminalView.resolveMonospaceFont(family: $0.fontFamily, size: $0.fontSize)
        }
        textView.font = skinContext?.resolvedFont(for: .windowBackground) ?? appearanceFont ?? defaultFont
    }
}
