import AppKit

@MainActor
protocol SidebarViewDelegate: AnyObject {
    func sidebarView(_ sidebar: SidebarView, didSelectChannelWithId id: UUID)
    func sidebarView(_ sidebar: SidebarView, contextMenuForChannelWithId id: UUID) -> NSMenu?
}

@MainActor
class SidebarView: NSView {
    weak var sidebarDelegate: SidebarViewDelegate?

    /// Skin context source. When set, propagates to every existing and
    /// newly created `SidebarTabEntry` so a skin swap reaches the rows.
    /// Nil uses the modern built-in Default constants.
    var skinContext: SkinContext? {
        didSet {
            refreshFromSkin()
            for entry in tabEntries.values {
                entry.skinContext = skinContext
            }
        }
    }

    private static let containerBg = NSColor(hex: "#121b27")!.cgColor

    @MainActor
    final class DocumentView: NSView {
        override var isFlipped: Bool { true }
    }

    private let scrollView = NSScrollView()
    private let documentView = DocumentView()
    private let stackView = NSStackView()
    private var tabEntries: [UUID: SidebarTabEntry] = [:]
    private var activeChannelId: UUID?

    private let entryHeight: CGFloat = 54
    private var lastLayoutSize: CGSize = .zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        setupViews()
        setupSkinObserver()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupViews()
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

    /// Apply the current skin's container fill (color / gradient / image)
    /// through `SkinContext.applyFill`, which handles all three. Nil
    /// skinContext falls back to the hardcoded pre-skinning color.
    private func refreshFromSkin() {
        guard let layer else { return }
        guard let ctx = skinContext else {
            layer.backgroundColor = Self.containerBg
            return
        }
        let resolved = ctx.currentState(for: .sidebarContainer)
        let backingScale = window?.backingScaleFactor ?? 2.0
        ctx.applyFill(to: layer, from: resolved, backingScale: backingScale)
        // Amplify Task 15 — border/corner/shadow on the sidebar
        // container. Per-row border/corner/shadow land in the per-
        // entry refresh path (below) since rows have their own
        // SurfaceKey (.sidebarRowNormal / .sidebarRowSelected / …).
        ctx.applyBorderAndCorner(to: layer, from: resolved)
    }

    override func layout() {
        super.layout()
        guard bounds.size != lastLayoutSize else { return }
        lastLayoutSize = bounds.size
        // Re-apply the container fill so gradient sublayers and ninepatch
        // image fills resize with the sidebar.
        refreshFromSkin()
    }

    private func setupViews() {
        wantsLayer = true
        layer?.backgroundColor = Self.containerBg

        stackView.orientation = .vertical
        stackView.alignment = .leading
        stackView.spacing = 2
        stackView.translatesAutoresizingMaskIntoConstraints = false

        documentView.translatesAutoresizingMaskIntoConstraints = false
        documentView.addSubview(stackView)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.documentView = documentView
        addSubview(scrollView)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            stackView.topAnchor.constraint(equalTo: documentView.topAnchor),
            stackView.leadingAnchor.constraint(equalTo: documentView.leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: documentView.trailingAnchor),
            stackView.bottomAnchor.constraint(equalTo: documentView.bottomAnchor),
        ])
    }

    func updateTabs(
        channels: [any ChannelController],
        activeId: UUID?,
        pinnedIds: Set<UUID> = [],
        notifications: [UUID: String] = [:],
        now: Date = Date(),
        staleThreshold: TimeInterval = 45 * 60,
        resolvedLabels: [UUID: String]? = nil
    ) {
        activeChannelId = activeId

        let currentIds = Set(channels.map { $0.channelId })
        let labels = resolvedLabels ?? ChannelDisplayLabelResolver.labels(for: channels)

        // Remove entries for channels that no longer exist
        for (id, entry) in tabEntries where !currentIds.contains(id) {
            stackView.removeArrangedSubview(entry)
            entry.removeFromSuperview()
            tabEntries.removeValue(forKey: id)
        }

        // Update existing entries in-place, create new ones as needed
        for (index, channel) in channels.enumerated() {
            let isPinned = pinnedIds.contains(channel.channelId)
            let notificationType = effectiveNotificationType(for: channel, explicitNotifications: notifications)
            let hasStaleInteraction = now.timeIntervalSince(channel.lastInteractionAt) >= staleThreshold

            if let existing = tabEntries[channel.channelId] {
                // Update in place — no alloc, no constraint churn
                existing.configure(
                    label: labels[channel.channelId] ?? channel.displayLabel,
                    channelType: channel.channelType,
                    tabIdentityIndicator: channel.tabIdentityIndicator,
                    navigationContext: channel.navigationContext,
                    hasUnread: channel.hasUnread,
                    state: channel.state,
                    persistentState: channel.persistentState,
                    isActive: channel.channelId == activeId,
                    elapsedTime: nil,
                    isPinned: isPinned,
                    notificationType: notificationType,
                    recoveryAction: channel.state == .stale ? channel.recoveryAction : nil,
                    hasStaleInteraction: hasStaleInteraction
                )
                // Reorder if needed
                let arrangedViews = stackView.arrangedSubviews
                if index < arrangedViews.count && arrangedViews[index] !== existing {
                    stackView.removeArrangedSubview(existing)
                    stackView.insertArrangedSubview(existing, at: index)
                }
            } else {
                // New channel — create entry
                let entry = SidebarTabEntry(frame: .zero)
                entry.sidebarView = self
                entry.channelId = channel.channelId
                entry.skinContext = skinContext
                entry.configure(
                    label: labels[channel.channelId] ?? channel.displayLabel,
                    channelType: channel.channelType,
                    tabIdentityIndicator: channel.tabIdentityIndicator,
                    navigationContext: channel.navigationContext,
                    hasUnread: channel.hasUnread,
                    state: channel.state,
                    persistentState: channel.persistentState,
                    isActive: channel.channelId == activeId,
                    elapsedTime: nil,
                    isPinned: isPinned,
                    notificationType: notificationType,
                    recoveryAction: channel.state == .stale ? channel.recoveryAction : nil,
                    hasStaleInteraction: hasStaleInteraction
                )
                entry.target = self
                entry.action = #selector(entryClicked(_:))
                entry.translatesAutoresizingMaskIntoConstraints = false

                stackView.insertArrangedSubview(entry, at: index)
                NSLayoutConstraint.activate([
                    entry.heightAnchor.constraint(equalToConstant: entryHeight),
                    entry.widthAnchor.constraint(equalTo: stackView.widthAnchor),
                ])

                tabEntries[channel.channelId] = entry
            }
        }

        // Force layout then auto-scroll to the active entry
        documentView.layoutSubtreeIfNeeded()
        if let activeId, let activeEntry = tabEntries[activeId] {
            activeEntry.scrollToVisible(activeEntry.bounds)
        }
    }

    @objc private func entryClicked(_ sender: SidebarTabEntry) {
        guard let id = sender.channelId else { return }
        sidebarDelegate?.sidebarView(self, didSelectChannelWithId: id)
    }

    private func effectiveNotificationType(
        for channel: any ChannelController,
        explicitNotifications: [UUID: String]
    ) -> String? {
        if channel.persistentState.kind == .needsApproval {
            return "permission_prompt"
        }
        return explicitNotifications[channel.channelId]
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        for (id, entry) in tabEntries {
            if entry.frame.contains(convert(point, to: entry.superview ?? self)) {
                return sidebarDelegate?.sidebarView(self, contextMenuForChannelWithId: id)
            }
        }
        return nil
    }
}

// MARK: - SidebarTabEntry

/// Sidebar entry backed by NSButton for native accessibility hit-test support.
/// Custom NSControl subclasses are not recognized by XCTest's isHittable check
/// after dynamic insertion (e.g., post-NSAlert.runModal()), because the
/// accessibility system only provides full hit-test integration for standard
/// AppKit control classes. NSButton gets this natively.
@MainActor
class SidebarTabEntry: HoverTrackingButton {
    // Built-in Default constants; standalone rows retain semantic state colors.
    // wired). The skinned path reproduces these exact values through
    // `SkinContext.builtInDefaults` state variants on `sidebarRowNormal`
    // and `sidebarRowIndicator`, so per-row notification / connection
    // state flows through state-variant resolution driven by this
    // entry's own `ReactiveUniformSnapshot` — two rows can paint
    // different colors at the same moment without a shared snapshot
    // lighting them both up.
    private static let defaultActiveBg = NSColor(hex: "#24485b")!.cgColor
    private static let defaultHoverBg = NSColor(hex: "#1a2838")!.cgColor
    private static let defaultPressedBg = NSColor(hex: "#1b3040")!.cgColor
    private static let defaultPermissionBg = NSColor(hex: "#4a391f")!.cgColor
    private static let defaultPermissionText = NSColor(hex: "#f0c674")!
    private static let defaultIdleBg = NSColor(hex: "#173a35")!.cgColor
    private static let defaultIdleText = NSColor(hex: "#75e6bd")!
    private static let defaultUnreadBg = NSColor(hex: "#203447")!.cgColor
    private static let defaultMetadataText = NSColor(hex: "#aebfcd")!
    private static let defaultStatusText = NSColor(hex: "#9db0c3")!

    // Per-entry reactive snapshot. Isolated from the shared snapshot
    // that drives global animations — writes here affect ONLY this
    // row's state-variant resolution.
    private let snapshot = ReactiveUniformSnapshot()

    /// Skin context source. Drives all per-state row colors (selected,
    /// unread, permission, idle) plus the connection-state indicator,
    /// via state variants evaluated against this entry's own snapshot.
    var skinContext: SkinContext? {
        didSet { configureLast() }
    }

    /// Cached last-configure arguments so a skin swap can re-apply
    /// the current state without the caller re-running updateTabs.
    private var lastConfigure: (() -> Void)?

    weak var sidebarView: SidebarView?
    var channelId: UUID?
    private(set) var isPressed = false

    private let leadingPill = NSView()
    private var leadingPillHeightConstraint: NSLayoutConstraint?
    private let labelField = NSTextField(labelWithString: "")
    private let metadataField = NSTextField(labelWithString: "")
    private let statusTextField = NSTextField(labelWithString: "")
    private let statusIndicator = NSTextField(labelWithString: "")

    var labelTextForTesting: String { labelField.stringValue }
    var detailTextForTesting: String { metadataField.stringValue }
    var stateMarkerForTesting: String { statusIndicator.stringValue }
    var statusTextForTesting: String { statusTextField.stringValue }
    var stateMarkerFrameForTesting: NSRect { statusIndicator.frame }
    var leadingPillHiddenForTesting: Bool { leadingPill.isHidden }
    var leadingPillFrameForTesting: NSRect { leadingPill.frame }
    var leadingPillColorForTesting: CGColor? { leadingPill.layer?.backgroundColor }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setupViews()
        setupSkinObserver()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupViews()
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
        configureLast()
    }

    /// Re-run the most recent configure call so skin changes take effect.
    /// No-op before the first `configure(...)` lands.
    private func configureLast() {
        lastConfigure?()
        applySkinFonts()
    }

    override func hoverStateDidChange(isInside: Bool) {
        configureLast()
    }

    func setPressedState(_ pressed: Bool) {
        guard isPressed != pressed else { return }
        isPressed = pressed
        configureLast()
    }

    func rowSurfaceKey(isActive: Bool, preservesSemanticState: Bool) -> SurfaceKey {
        if isActive { return .sidebarRowSelected }
        if preservesSemanticState { return .sidebarRowNormal }
        if isPressed { return .sidebarRowPressed }
        return isPointerInside ? .sidebarRowHover : .sidebarRowNormal
    }

    func rowSpriteState(isActive: Bool) -> SpriteState {
        if isPressed { return .pressed }
        if isPointerInside { return .hover }
        if isActive { return .active }
        return .normal
    }

    /// Amplify Task 13 — apply skin-defined font to the row's labels.
    /// Nil context or nil resolved font preserves the native proportional
    /// defaults used by standalone fixtures and the built-in appearance.
    private func applySkinFonts() {
        guard let ctx = skinContext else { return }
        if let font = ctx.resolvedFont(for: .sidebarRowNormal) {
            labelField.font = font
            // statusTextField stays smaller; derive by scaling if
            // the skin didn't ship a per-surface font for it.
            statusTextField.font = NSFontManager.shared.convert(
                font,
                toSize: font.pointSize * 0.85
            )
            metadataField.font = NSFontManager.shared.convert(
                font,
                toSize: font.pointSize * 0.85
            )
        }
    }

    /// Apply the resolved surface fill (solid color, gradient, image,
    /// ninepatch, or sprite sheet) via `SkinContext.applyFill`.
    private func applySurfaceFill(
        _ resolved: SkinContext.ResolvedSurface?,
        to targetLayer: CALayer,
        spriteState: SpriteState = .normal,
        fallbackColor: CGColor?
    ) {
        guard let ctx = skinContext, let resolved else {
            targetLayer.contents = nil
            targetLayer.backgroundColor = fallbackColor
            return
        }
        let backingScale = window?.backingScaleFactor ?? 2.0
        ctx.applyFill(
            to: targetLayer,
            from: resolved,
            backingScale: backingScale,
            spriteState: spriteState
        )
    }

    private func resolvedSurface(for key: SurfaceKey) -> SkinContext.ResolvedSurface? {
        skinContext?.currentState(for: key, with: snapshot)
    }

    // MARK: - Standalone-rendering fallbacks
    //
    // When no SkinContext is wired (XCUITest fixtures, previews,
    // standalone harnesses), these reproduce the pre-skinning per-
    // state colors so the row still renders correctly. The skinned
    // path produces identical colors via `SkinContext.builtInDefaults`
    // state variants — Task 11 hot reload can override any of these.

    private func fallbackNormalBg(hasUnread: Bool, notificationType: String?) -> CGColor? {
        if notificationType == "permission_prompt" { return Self.defaultPermissionBg }
        if notificationType == "idle_prompt" { return Self.defaultIdleBg }
        if hasUnread { return Self.defaultUnreadBg }
        if isPressed { return Self.defaultPressedBg }
        if isPointerInside { return Self.defaultHoverBg }
        return nil  // Transparent — the pre-skinning default.
    }

    private func fallbackText(isActive: Bool, hasUnread: Bool, notificationType: String?) -> NSColor {
        if isActive { return .white }
        if notificationType == "permission_prompt" { return Self.defaultPermissionText }
        if notificationType == "idle_prompt" { return Self.defaultIdleText }
        if hasUnread { return .white }
        return .lightGray
    }

    private func fallbackIndicator(state: ChannelState) -> CGColor {
        switch state {
        case .active:       return NSColor.systemGreen.cgColor
        case .connecting:   return NSColor.systemYellow.cgColor
        case .disconnected: return NSColor.systemRed.cgColor
        case .stale:        return NSColor.systemOrange.cgColor
        }
    }

    private func setupViews() {
        // Suppress default NSButton chrome — we draw everything with custom subviews
        title = ""
        isBordered = false
        imagePosition = .noImage

        wantsLayer = true
        layer?.cornerRadius = 4

        labelField.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        labelField.textColor = NSColor.labelColor
        labelField.lineBreakMode = .byTruncatingTail
        labelField.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        labelField.translatesAutoresizingMaskIntoConstraints = false

        metadataField.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        metadataField.textColor = Self.defaultMetadataText
        metadataField.lineBreakMode = .byTruncatingMiddle
        metadataField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        metadataField.translatesAutoresizingMaskIntoConstraints = false

        statusIndicator.wantsLayer = true
        statusIndicator.layer?.cornerRadius = 4
        statusIndicator.alignment = .center
        statusIndicator.font = NSFont.systemFont(ofSize: 10, weight: .bold)
        statusIndicator.textColor = .white
        statusIndicator.setContentHuggingPriority(.required, for: .horizontal)
        statusIndicator.setContentCompressionResistancePriority(.required, for: .horizontal)
        statusIndicator.translatesAutoresizingMaskIntoConstraints = false

        statusTextField.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        statusTextField.textColor = Self.defaultStatusText
        statusTextField.lineBreakMode = .byTruncatingTail
        statusTextField.setContentHuggingPriority(.required, for: .horizontal)
        statusTextField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusTextField.translatesAutoresizingMaskIntoConstraints = false

        leadingPill.wantsLayer = true
        leadingPill.layer?.cornerRadius = 1.5
        leadingPill.isHidden = true
        leadingPill.translatesAutoresizingMaskIntoConstraints = false

        // Subviews are decorative parts of a single accessible button — they must
        // not be accessibility elements, otherwise the hit test resolves to the
        // child NSTextField instead of the entry.
        for child in [leadingPill, statusIndicator, labelField, metadataField, statusTextField] as [NSView] {
            child.setAccessibilityElement(false)
        }

        addSubview(leadingPill)
        addSubview(statusIndicator)
        addSubview(labelField)
        addSubview(metadataField)
        addSubview(statusTextField)

        let pillHeight = leadingPill.heightAnchor.constraint(equalToConstant: 24)
        leadingPillHeightConstraint = pillHeight

        NSLayoutConstraint.activate([
            leadingPill.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            leadingPill.centerYAnchor.constraint(equalTo: centerYAnchor),
            leadingPill.widthAnchor.constraint(equalToConstant: 3),
            pillHeight,

            statusIndicator.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            statusIndicator.centerYAnchor.constraint(equalTo: centerYAnchor),
            statusIndicator.widthAnchor.constraint(greaterThanOrEqualToConstant: 14),
            statusIndicator.heightAnchor.constraint(equalToConstant: 14),

            labelField.leadingAnchor.constraint(equalTo: statusIndicator.trailingAnchor, constant: 6),
            labelField.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            labelField.trailingAnchor.constraint(lessThanOrEqualTo: statusTextField.leadingAnchor, constant: -6),

            metadataField.leadingAnchor.constraint(equalTo: labelField.leadingAnchor),
            metadataField.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
            metadataField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),

            statusTextField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            statusTextField.firstBaselineAnchor.constraint(equalTo: labelField.firstBaselineAnchor),
        ])
    }

    func configure(
        label: String,
        channelType: ChannelType = .shell,
        tabIdentityIndicator: ChannelTabIdentityIndicator? = nil,
        navigationContext: ChannelNavigationContext? = nil,
        hasUnread: Bool,
        state: ChannelState,
        persistentState: PersistentChannelState? = nil,
        isActive: Bool,
        elapsedTime: String? = nil,
        isPinned: Bool = false,
        notificationType: String? = nil,
        recoveryAction: ChannelRecoveryAction? = nil,
        hasStaleInteraction: Bool = false
    ) {
        // Stash the call so a later skin swap can re-apply the same
        // state without the caller re-running updateTabs.
        lastConfigure = { [weak self] in
            self?.applyConfigure(
                label: label,
                channelType: channelType,
                tabIdentityIndicator: tabIdentityIndicator,
                navigationContext: navigationContext,
                hasUnread: hasUnread,
                state: state,
                persistentState: persistentState,
                isActive: isActive,
                elapsedTime: elapsedTime,
                isPinned: isPinned,
                notificationType: notificationType,
                recoveryAction: recoveryAction,
                hasStaleInteraction: hasStaleInteraction
            )
        }
        lastConfigure?()
    }

    private func applyConfigure(
        label: String,
        channelType: ChannelType,
        tabIdentityIndicator: ChannelTabIdentityIndicator?,
        navigationContext: ChannelNavigationContext?,
        hasUnread: Bool,
        state: ChannelState,
        persistentState: PersistentChannelState?,
        isActive: Bool,
        elapsedTime: String?,
        isPinned: Bool,
        notificationType: String?,
        recoveryAction: ChannelRecoveryAction?,
        hasStaleInteraction: Bool
    ) {
        let identityPrefixedLabel = (tabIdentityIndicator?.tabPrefix ?? "") + label
        let displayTitle = isPinned ? "\u{1F4CC} \(identityPrefixedLabel)" : identityPrefixedLabel
        labelField.stringValue = displayTitle
        metadataField.stringValue = navigationContext?.detailText ?? channelType.sidebarPrefix

        // Map durable persistent tab truth into this row's snapshot so
        // state-variant resolution picks the right fill + text. Legacy
        // notificationType is still accepted for old hook callers, but it
        // no longer owns needs-approval/error/stale visual truth when a
        // PersistentChannelState is available.
        //   notificationKind: 0 none, 1 info, 2 warn/needs-approval, 3 error
        //   channelConnectionState: 0 usable, 1 attention, 2 error/disconnected, 3 stale
        //   channelUnread: 0/1
        //   channelIsActive: 0/1 (the currently-focused tab)
        let effectiveNotificationType: String? = {
            guard let persistentState else { return notificationType }
            switch persistentState.kind {
            case .ready, .running:
                return notificationType
            case .needsApproval:
                return "permission_prompt"
            case .disconnected, .error, .stale:
                return nil
            }
        }()
        let needsApproval = effectiveNotificationType == "permission_prompt"
        let notificationKind: Int32
        let connectionState: Int32
        if needsApproval {
            notificationKind = PersistentChannelStateKind.needsApproval.reactiveNotificationKindOrdinal
            connectionState = PersistentChannelStateKind.needsApproval.reactiveChannelConnectionOrdinal
        } else if let persistentState {
            notificationKind = effectiveNotificationType == "idle_prompt"
                ? 1
                : persistentState.kind.reactiveNotificationKindOrdinal
            connectionState = persistentState.kind.reactiveChannelConnectionOrdinal
        } else {
            switch effectiveNotificationType {
            case "idle_prompt":       notificationKind = 1
            case "permission_prompt": notificationKind = 2
            default:                  notificationKind = 0
            }
            switch state {
            case .active:       connectionState = 0
            case .connecting:   connectionState = 1
            case .disconnected: connectionState = 2
            case .stale:        connectionState = 3
            }
        }
        snapshot.setChannelState(
            channelId: channelId.map { Int32(truncatingIfNeeded: $0.hashValue) } ?? 0,
            isActive: isActive ? 1 : 0,
            unread: hasUnread ? 1 : 0
        )
        snapshot.setChannelConnectionState(connectionState)
        snapshot.setNotificationKind(notificationKind)
        if let persistentState {
            snapshot.setAgentState(persistentState.kind.reactiveAgentStateOrdinal)
        }

        let showsRoutineStaleInteraction = hasStaleInteraction
            && !hasUnread
            && effectiveNotificationType == nil
            && recoveryAction == nil
            && (persistentState == nil || persistentState?.kind == .ready || persistentState?.kind == .running)

        // Status text is view-level content (not a color) — drive it here.
        // Persistent state text remains explicit at compact widths. The marker
        // is the non-color signal; the text is the readable semantic label.
        if needsApproval {
            statusTextField.stringValue = "Approval"
        } else if let persistentState {
            switch persistentState.kind {
            case .ready: statusTextField.stringValue = ""
            case .disconnected: statusTextField.stringValue = "disconnected"
            case .running: statusTextField.stringValue = "Running"
            case .needsApproval: statusTextField.stringValue = "Approval"
            case .error: statusTextField.stringValue = persistentState.reason ?? "error"
            case .stale: statusTextField.stringValue = recoveryAction?.surfaceStatusText ?? persistentState.reason ?? "stale"
            }
        } else {
            switch state {
            case .active:       statusTextField.stringValue = ""
            case .connecting:   statusTextField.stringValue = "connecting..."
            case .disconnected: statusTextField.stringValue = "disconnected"
            case .stale:        statusTextField.stringValue = recoveryAction?.surfaceStatusText ?? "stale"
            }
        }
        if persistentState == nil, notificationType == "idle_prompt" {
            statusTextField.stringValue = ""
        } else if showsRoutineStaleInteraction {
            statusTextField.stringValue = "stale"
        }

        // Row fill + text: when this tab is the focused one, paint
        // `sidebar.row.selected` (which has no notification variants —
        // selection wins over notification). Otherwise paint
        // `sidebar.row.normal`, whose state variants express unread /
        // permission / idle via this entry's private snapshot.
        let preservesSemanticState = hasUnread || notificationKind != 0 || connectionState != 0
        let rowKey = rowSurfaceKey(
            isActive: isActive,
            preservesSemanticState: preservesSemanticState
        )
        let rowSurface = resolvedSurface(for: rowKey)
        if let layer {
            applySurfaceFill(
                rowSurface,
                to: layer,
                spriteState: rowSpriteState(isActive: isActive),
                fallbackColor: isActive
                    ? Self.defaultActiveBg
                    : fallbackNormalBg(hasUnread: hasUnread, notificationType: effectiveNotificationType)
            )
            if let rowSurface {
                skinContext?.applyBorderAndCorner(to: layer, from: rowSurface)
            } else {
                layer.borderWidth = 0
            }
        }
        layer?.opacity = showsRoutineStaleInteraction ? 0.72 : 1.0
        let rowTextColor = rowSurface?.text.color
        labelField.textColor = rowTextColor ?? fallbackText(isActive: isActive, hasUnread: hasUnread, notificationType: effectiveNotificationType)
        labelField.setContentCompressionResistancePriority(needsApproval ? .defaultLow : .defaultHigh, for: .horizontal)
        statusTextField.setContentCompressionResistancePriority(needsApproval ? .required : .defaultLow, for: .horizontal)
        if needsApproval {
            let approvalColor = isActive
                ? resolvedSurface(for: .sidebarRowNormal)?.text.color
                : rowTextColor
            statusTextField.textColor = approvalColor ?? Self.defaultPermissionText
        } else {
            statusTextField.textColor = Self.defaultStatusText
        }

        if isActive {
            leadingPill.isHidden = false
            leadingPillHeightConstraint?.constant = 24
            let accent = (rowSurface?.border?.color).flatMap { $0.alphaComponent > 0 ? $0 : nil }
                ?? rowTextColor
                ?? .white
            leadingPill.layer?.backgroundColor = accent.cgColor
        } else if hasUnread {
            leadingPill.isHidden = false
            leadingPillHeightConstraint?.constant = 8
            let unreadAccent = rowTextColor ?? .white
            leadingPill.layer?.backgroundColor = unreadAccent.cgColor
        } else {
            leadingPill.isHidden = true
        }

        // Status marker flows from the skin's state variant. The symbol keeps
        // running/approval/error/stale distinct when colors are unavailable.
        let indicatorSurface = resolvedSurface(for: .sidebarRowIndicator)
        statusIndicator.stringValue = indicatorSurface?.marker?.symbol ?? "•"
        if let indicatorLayer = statusIndicator.layer {
            applySurfaceFill(
                indicatorSurface,
                to: indicatorLayer,
                fallbackColor: fallbackIndicator(state: state)
            )
            if let indicatorSurface {
                skinContext?.applyBorderAndCorner(to: indicatorLayer, from: indicatorSurface)
            }
        }
        statusIndicator.textColor = indicatorSurface?.text.color ?? .white

        // NSButton provides native accessibility — just set the metadata.
        // The title shows the dynamic display label (may change with directory).
        // The identifier uses the label for test discoverability.
        let accessibleTitle = displayTitle
        setAccessibilityTitle(accessibleTitle)
        setAccessibilityLabel(
            needsApproval
                ? "\(accessibleTitle), approval needed"
                : accessibleTitle
        )
        setAccessibilityIdentifier("sidebar-\(label)")

        let richToolTip = Self.formattedToolTip(
            displayTitle: displayTitle,
            channelType: channelType,
            tabIdentityIndicator: tabIdentityIndicator,
            navigationContext: navigationContext,
            state: state,
            persistentState: persistentState,
            needsApproval: needsApproval,
            showsRoutineStaleInteraction: showsRoutineStaleInteraction,
            recoveryAction: recoveryAction
        )
        toolTip = richToolTip

        if let recoveryAction, state == .stale {
            let guidance = recoveryAction.operatorGuidance
            setAccessibilityValue("stale: \(recoveryAction.surfaceStatusText)")
            let context = navigationContext?.accessibilityDescription
            setAccessibilityHelp([context, guidance].compactMap { $0 }.joined(separator: ". "))
        } else {
            setAccessibilityHelp(navigationContext?.accessibilityDescription)
        }

        let persistentAccessibilityValue: String? = {
            guard let persistentState else { return nil }
            switch persistentState.kind {
            case .needsApproval:
                return "needs-approval"
            case .disconnected:
                return "disconnected"
            case .error:
                return persistentState.reason.map { "error: \($0)" } ?? "error"
            case .stale:
                return persistentState.reason.map { "stale: \($0)" } ?? "stale"
            case .ready:
                return "ready"
            case .running:
                return "running"
            }
        }()
        if recoveryAction == nil,
           let persistentAccessibilityValue,
           persistentState?.kind != .ready,
           persistentState?.kind != .running {
            setAccessibilityValue(persistentAccessibilityValue)
        } else if recoveryAction == nil, let effectiveNotificationType {
            switch effectiveNotificationType {
            case "idle_prompt": setAccessibilityValue("ready")
            case "permission_prompt": setAccessibilityValue("needs-approval")
            default: setAccessibilityValue(effectiveNotificationType)
            }
        } else if recoveryAction == nil, showsRoutineStaleInteraction {
            setAccessibilityValue("stale-interaction")
        } else if recoveryAction == nil, let persistentAccessibilityValue {
            setAccessibilityValue(persistentAccessibilityValue)
        } else if recoveryAction == nil, state == .disconnected {
            setAccessibilityValue("disconnected")
        } else if recoveryAction == nil {
            setAccessibilityValue(isActive ? "active" : "normal")
        }
    }

    override func mouseDown(with event: NSEvent) {
        setPressedState(true)
        defer { setPressedState(false) }
        if let action, let target {
            NSApp.sendAction(action, to: target, from: self)
        }
    }

    private static func formattedToolTip(
        displayTitle: String,
        channelType: ChannelType,
        tabIdentityIndicator: ChannelTabIdentityIndicator?,
        navigationContext: ChannelNavigationContext?,
        state: ChannelState,
        persistentState: PersistentChannelState?,
        needsApproval: Bool,
        showsRoutineStaleInteraction: Bool,
        recoveryAction: ChannelRecoveryAction?
    ) -> String {
        let identity = tabIdentityIndicator?.accessibilityLabel ?? navigationContext?.identityLabel
        let clientIdentity: String
        if let identity, !identity.isEmpty,
           identity.caseInsensitiveCompare(channelType.sidebarPrefix) != .orderedSame {
            clientIdentity = "\(channelType.sidebarPrefix) • \(identity)"
        } else {
            clientIdentity = channelType.sidebarPrefix
        }

        let stateLabel: String
        if needsApproval || persistentState?.kind == .needsApproval {
            stateLabel = "awaiting approval"
        } else if persistentState?.kind == .disconnected || state == .disconnected {
            stateLabel = "disconnected"
        } else if persistentState?.kind == .error {
            stateLabel = persistentState?.reason.map { "error: \($0)" } ?? "error"
        } else if state == .stale || persistentState?.kind == .stale {
            if let recoveryAction {
                stateLabel = "stale (\(recoveryAction.surfaceStatusText))"
            } else if let reason = persistentState?.reason {
                stateLabel = "stale (\(reason))"
            } else {
                stateLabel = "stale"
            }
        } else if state == .connecting {
            stateLabel = "connecting"
        } else if showsRoutineStaleInteraction {
            stateLabel = "stale (idle)"
        } else {
            stateLabel = "active"
        }

        var lines = ["\(displayTitle) (\(clientIdentity))"]
        if let location = navigationContext?.locationPath, !location.isEmpty {
            lines.append(location)
        }
        lines.append("State: \(stateLabel)")
        if let recoveryAction, state == .stale {
            lines.append(recoveryAction.operatorGuidance)
        }
        return lines.joined(separator: "\n")
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        if let sidebarView, let channelId {
            return sidebarView.sidebarDelegate?.sidebarView(sidebarView, contextMenuForChannelWithId: channelId)
        }
        return super.menu(for: event)
    }
}
