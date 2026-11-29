import AppKit

@MainActor
final class VesselSeamView: NSView {
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = NSUserInterfaceItemIdentifier("vessel-seam")
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        apply(style: .flat)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) not implemented")
    }

    func apply(style: VesselSeamStyle) {
        switch style {
        case .flat, .unsupported(_):
            layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.55).cgColor
        case .mechanical:
            layer?.backgroundColor = NSColor.clear.cgColor
        }
    }
}
