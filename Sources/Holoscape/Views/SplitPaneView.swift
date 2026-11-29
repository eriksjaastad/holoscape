import AppKit

@MainActor
protocol SplitPaneViewDelegate: AnyObject {
    func splitPaneViewDidClick(_ pane: SplitPaneView)
}

@MainActor
class SplitPaneView: NSView {
    private static let defaultActiveBorder = NSColor.systemBlue.withAlphaComponent(0.6).cgColor
    private static let clearBorder = NSColor.clear.cgColor
    private static let defaultContentInset: CGFloat = 6

    let paneId: UUID
    var channelId: UUID?
    weak var paneDelegate: SplitPaneViewDelegate?
    private var contentView: NSView?
    private var contentTopConstraint: NSLayoutConstraint?
    private var contentBottomConstraint: NSLayoutConstraint?
    private var contentLeadingConstraint: NSLayoutConstraint?
    private var contentTrailingConstraint: NSLayoutConstraint?
    private var compositor: MetalCompositor?

    /// Skin context source. Nil falls back to the hardcoded active-border
    /// color and 6pt content inset below (standalone rendering path).
    var skinContext: SkinContext? {
        didSet { refreshFromSkin() }
    }

    var isActivePane: Bool = false {
        didSet { applyBorder() }
    }

    var contentInsetsForTesting: NSEdgeInsets {
        resolvedContentInsets()
    }

    private func applyBorder() {
        let active = activeBorderColor()
        layer?.borderColor = isActivePane ? active : Self.clearBorder
        layer?.borderWidth = isActivePane ? 2 : 0
    }

    /// Resolve the active-pane border color from the splitPane.divider
    /// surface's `border` field if a skin defines one; otherwise use
    /// the hardcoded system-blue default.
    private func activeBorderColor() -> CGColor {
        guard let ctx = skinContext,
              let border = ctx.currentState(for: .splitPaneDivider).border else {
            return Self.defaultActiveBorder
        }
        return border.color.cgColor
    }

    /// Resolve the terminal container padding from `SurfaceKey.terminalContainerPadding`.
    /// Falls back to a uniform 6pt inset when no skin is wired or the surface
    /// does not specify non-zero padding.
    private func resolvedContentInsets() -> NSEdgeInsets {
        if let ctx = skinContext {
            let padding = ctx.currentState(for: .terminalContainerPadding).padding
            if padding.top != 0 || padding.left != 0 || padding.bottom != 0 || padding.right != 0 {
                return padding
            }
        }
        return NSEdgeInsets(
            top: Self.defaultContentInset,
            left: Self.defaultContentInset,
            bottom: Self.defaultContentInset,
            right: Self.defaultContentInset
        )
    }

    private func applyContentPadding() {
        let insets = resolvedContentInsets()
        contentTopConstraint?.constant = insets.top
        contentBottomConstraint?.constant = -insets.bottom
        contentLeadingConstraint?.constant = insets.left
        contentTrailingConstraint?.constant = -insets.right
    }

    init(paneId: UUID) {
        self.paneId = paneId
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 2
        setupSkinObserver()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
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

    private func refreshFromSkin() {
        // Re-apply the current active/inactive state and content padding
        // so a skin change picks up new border and padding values.
        applyBorder()
        applyContentPadding()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not implemented")
    }

    func showContent(_ view: NSView, compiledShader: CompiledShader? = nil) {
        if contentView === view {
            // Same view — just update the compositor
            stopCompositor()
            if let compiledShader {
                startCompositor(shader: compiledShader, sourceView: view)
            }
            return
        }
        contentView?.removeFromSuperview()
        stopCompositor()
        contentView = view
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        let insets = resolvedContentInsets()
        let top = view.topAnchor.constraint(equalTo: topAnchor, constant: insets.top)
        let bottom = view.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -insets.bottom)
        let leading = view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.left)
        let trailing = view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -insets.right)
        contentTopConstraint = top
        contentBottomConstraint = bottom
        contentLeadingConstraint = leading
        contentTrailingConstraint = trailing
        NSLayoutConstraint.activate([top, bottom, leading, trailing])

        if let compiledShader {
            startCompositor(shader: compiledShader, sourceView: view)
        }
    }

    func clearContent() {
        stopCompositor()
        contentView?.removeFromSuperview()
        contentView = nil
        contentTopConstraint = nil
        contentBottomConstraint = nil
        contentLeadingConstraint = nil
        contentTrailingConstraint = nil
    }

    // MARK: - Metal compositor

    private func startCompositor(shader: CompiledShader, sourceView: NSView) {
        do {
            let comp = try MetalCompositor(
                compiledShader: shader,
                sourceView: sourceView,
                hostView: self
            )
            comp.start()
            compositor = comp
        } catch {
            NSLog("[SHADER] MetalCompositor init FAILED: \(error)")
        }
    }

    private func stopCompositor() {
        compositor?.stop()
        compositor = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopCompositor()
        }
    }

    override func layout() {
        super.layout()
        compositor?.updateLayout()
    }

    override func mouseDown(with event: NSEvent) {
        paneDelegate?.splitPaneViewDidClick(self)
        super.mouseDown(with: event)
    }
}
