import AppKit

@MainActor
protocol SplitPaneManagerDelegate: AnyObject {
    func splitPaneManager(_ manager: SplitPaneManager, activePaneDidChange channelId: UUID?)
}

@MainActor
class SplitPaneManager: NSView, SplitPaneViewDelegate {
    weak var splitDelegate: SplitPaneManagerDelegate?

    /// Forward-propagated to every `SplitPaneView` we spawn. Assigning
    /// after the fact also retrofits any existing panes so a skin swap
    /// from MainWindowController reaches deep into the split graph.
    var skinContext: SkinContext? {
        didSet {
            for pane in panes {
                pane.skinContext = skinContext
            }
        }
    }

    private var panes: [SplitPaneView] = []
    private var rootSplitView: NSSplitView?
    private(set) var activePaneId: UUID?

    var activeChannelId: UUID? {
        panes.first { $0.paneId == activePaneId }?.channelId
    }

    var paneCount: Int { panes.count }

    override init(frame: NSRect) {
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not implemented")
    }

    /// Show content in the single pane (or active pane if split).
    func showContent(_ view: NSView, channelId: UUID, compiledShader: CompiledShader? = nil) {
        if panes.isEmpty {
            // Create initial single pane
            let pane = createPane()
            pane.channelId = channelId
            pane.showContent(view, compiledShader: compiledShader)
            pane.isActivePane = true
            activePaneId = pane.paneId
            installPaneHierarchy()
        } else if let existingPane = panes.first(where: { $0.channelId == channelId }) {
            // Channel already displayed — activate its pane, update compositor
            setActivePane(existingPane.paneId)
            existingPane.showContent(view, compiledShader: compiledShader)
        } else if let activePane = panes.first(where: { $0.paneId == activePaneId }) {
            activePane.channelId = channelId
            activePane.showContent(view, compiledShader: compiledShader)
        }
    }

    func clearContent() {
        for pane in panes {
            pane.clearContent()
            pane.removeFromSuperview()
        }
        panes.removeAll()
        rootSplitView?.removeFromSuperview()
        rootSplitView = nil
        activePaneId = nil
    }

    /// Split the active pane horizontally (left/right).
    func splitHorizontal() {
        split(isVertical: true)
    }

    /// Split the active pane vertically (top/bottom).
    func splitVertical() {
        split(isVertical: false)
    }

    private func split(isVertical: Bool) {
        guard panes.count < 4 else { return }
        guard let activePane = panes.first(where: { $0.paneId == activePaneId }) else { return }

        let isFirstSplit = rootSplitView == nil
        let newPane = createPane()

        if isFirstSplit {
            // First split: wrap in NSSplitView
            activePane.removeFromSuperview()
            let splitView = Self.makeSplitView(isVertical: isVertical, arranging: [activePane, newPane])
            splitView.frame = bounds
            pinToEdges(splitView)
            rootSplitView = splitView
            layoutSubtreeIfNeeded()
            let span = isVertical ? bounds.width : bounds.height
            if span > 0 {
                splitView.setPosition(span / 2, ofDividerAt: 0)
                layoutSubtreeIfNeeded()
            }
        } else if let parentSplit = activePane.superview as? NSSplitView {
            if parentSplit.isVertical == isVertical {
                layoutSubtreeIfNeeded()
                let oldSubviews = parentSplit.arrangedSubviews
                var spans = oldSubviews.map { parentSplit.isVertical ? $0.frame.width : $0.frame.height }
                if let activeIndex = oldSubviews.firstIndex(where: { $0 === activePane }) {
                    let originalSpan = spans[activeIndex]
                    if originalSpan > 0 {
                        spans[activeIndex] = originalSpan / 2
                        spans.insert(originalSpan / 2, at: activeIndex + 1)
                    } else {
                        spans.insert(0, at: activeIndex + 1)
                    }
                    parentSplit.insertArrangedSubview(newPane, at: activeIndex + 1)
                } else {
                    if let last = spans.last, last > 0 {
                        spans[spans.count - 1] = last / 2
                        spans.append(last / 2)
                    } else {
                        spans.append(0)
                    }
                    parentSplit.addArrangedSubview(newPane)
                }
                layoutSubtreeIfNeeded()
                let totalSpan = parentSplit.isVertical ? parentSplit.bounds.width : parentSplit.bounds.height
                let dividerThickness = parentSplit.dividerThickness
                if spans.allSatisfy({ $0 > 0 }) {
                    var cursor: CGFloat = 0
                    for index in 0..<max(0, spans.count - 1) {
                        cursor += spans[index]
                        parentSplit.setPosition(cursor, ofDividerAt: index)
                        cursor += dividerThickness
                    }
                    layoutSubtreeIfNeeded()
                } else if totalSpan > 0, parentSplit.arrangedSubviews.count > 1 {
                    Self.distributeEqualSpans(in: parentSplit)
                    layoutSubtreeIfNeeded()
                }
            } else {
                layoutSubtreeIfNeeded()
                let replacedFrame = activePane.frame
                let dividerCount = max(0, parentSplit.arrangedSubviews.count - 1)
                let priorDividerPositions = (0..<dividerCount).map { index -> CGFloat in
                    let subview = parentSplit.arrangedSubviews[index]
                    return parentSplit.isVertical ? subview.frame.maxX : subview.frame.maxY
                }
                let activeIndex = parentSplit.arrangedSubviews.firstIndex(where: { $0 === activePane })
                    ?? parentSplit.arrangedSubviews.count
                activePane.removeFromSuperview()
                let nestedSplit = Self.makeSplitView(isVertical: isVertical, arranging: [activePane, newPane])
                if replacedFrame.width > 0, replacedFrame.height > 0 {
                    nestedSplit.frame = replacedFrame
                }
                parentSplit.insertArrangedSubview(nestedSplit, at: activeIndex)
                for (index, position) in priorDividerPositions.enumerated() {
                    parentSplit.setPosition(position, ofDividerAt: index)
                }
                layoutSubtreeIfNeeded()
                let nestedSpan = isVertical ? nestedSplit.bounds.width : nestedSplit.bounds.height
                if nestedSpan > 0 {
                    nestedSplit.setPosition(nestedSpan / 2, ofDividerAt: 0)
                    layoutSubtreeIfNeeded()
                }
            }
        } else if let rootSplit = rootSplitView {
            // Subsequent splits: add to root
            rootSplit.addArrangedSubview(newPane)
        }

        setActivePane(newPane.paneId)
    }

    /// Close the active pane.
    func closeActivePane() {
        guard panes.count > 1, let activePaneId else { return }
        removePane(id: activePaneId)
    }

    /// Remove the pane displaying a specific channel.
    func removeChannel(channelId: UUID) {
        if let pane = panes.first(where: { $0.channelId == channelId }) {
            if panes.count > 1 {
                removePane(id: pane.paneId)
            } else {
                pane.clearContent()
                pane.channelId = nil
            }
        }
    }

    private func removePane(id: UUID) {
        guard let index = panes.firstIndex(where: { $0.paneId == id }) else { return }
        let pane = panes[index]
        let parentSplit = pane.superview as? NSSplitView
        pane.removeFromSuperview()
        panes.remove(at: index)

        if panes.count == 1 {
            // Return to single pane — remove split view
            let remaining = panes[0]
            remaining.removeFromSuperview()
            rootSplitView?.removeFromSuperview()
            rootSplitView = nil
            pinToEdges(remaining)
        } else if let parentSplit {
            collapseSingleChildSplitIfNeeded(parentSplit)
        }

        // Activate first remaining pane
        if let first = panes.first {
            setActivePane(first.paneId)
        }
    }

    private static func makeSplitView(isVertical: Bool, arranging subviews: [NSView]) -> NSSplitView {
        let splitView = NSSplitView()
        splitView.isVertical = isVertical
        splitView.dividerStyle = .thin
        splitView.translatesAutoresizingMaskIntoConstraints = false
        for view in subviews {
            splitView.addArrangedSubview(view)
        }
        return splitView
    }

    private func pinToEdges(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: topAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor),
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    private func collapseSingleChildSplitIfNeeded(_ splitView: NSSplitView) {
        var current: NSSplitView? = splitView
        while let split = current, split.arrangedSubviews.count == 1 {
            let survivor = split.arrangedSubviews[0]
            if split === rootSplitView {
                if let survivorSplit = survivor as? NSSplitView {
                    survivorSplit.removeFromSuperview()
                    split.removeFromSuperview()
                    pinToEdges(survivorSplit)
                    rootSplitView = survivorSplit
                    current = survivorSplit
                    continue
                }
                break
            }
            guard let grandParent = split.superview as? NSSplitView,
                  let idx = grandParent.arrangedSubviews.firstIndex(where: { $0 === split }) else {
                break
            }
            survivor.removeFromSuperview()
            split.removeFromSuperview()
            grandParent.insertArrangedSubview(survivor, at: idx)
            current = grandParent
        }
    }

    func setActivePane(_ paneId: UUID) {
        activePaneId = paneId
        for pane in panes {
            pane.isActivePane = pane.paneId == paneId
        }
        if let channelId = activeChannelId {
            splitDelegate?.splitPaneManager(self, activePaneDidChange: channelId)
        }
    }

    /// Export layout for persistence.
    func exportLayout() -> SplitLayoutConfig {
        let rootNode = exportHierarchyNode()
        let orderedPanes: [PaneConfig]
        if let rootNode {
            orderedPanes = Self.flattenPaneConfigs(from: rootNode)
        } else {
            orderedPanes = panes.compactMap { pane -> PaneConfig? in
                guard let channelId = pane.channelId else { return nil }
                return PaneConfig(paneId: pane.paneId, channelId: channelId)
            }
        }
        return SplitLayoutConfig(panes: orderedPanes, activePaneId: activePaneId, rootNode: rootNode)
    }

    private func exportHierarchyNode() -> SplitLayoutNode? {
        if let rootSplitView {
            return exportNode(for: rootSplitView)
        }
        guard let singlePane = panes.first, let channelId = singlePane.channelId else {
            return nil
        }
        return .pane(PaneConfig(paneId: singlePane.paneId, channelId: channelId))
    }

    private func exportNode(for view: NSView) -> SplitLayoutNode? {
        if let pane = view as? SplitPaneView {
            guard let channelId = pane.channelId else { return nil }
            return .pane(PaneConfig(paneId: pane.paneId, channelId: channelId))
        }
        if let split = view as? NSSplitView {
            let children = split.arrangedSubviews.compactMap { exportNode(for: $0) }
            if children.isEmpty { return nil }
            if children.count == 1 { return children[0] }
            return .split(isVertical: split.isVertical, children: children)
        }
        return nil
    }

    private static func flattenPaneConfigs(from node: SplitLayoutNode) -> [PaneConfig] {
        switch node {
        case .pane(let config):
            return [config]
        case .split(_, let children):
            return children.flatMap { flattenPaneConfigs(from: $0) }
        }
    }

    /// Restore the persisted panes whose channels are still available.
    ///
    /// Persisted channel metadata and live controller registration are the
    /// authority: stale or duplicate pane entries are ignored rather than
    /// creating blank panes or moving one channel view between two panes.
    @discardableResult
    func restoreLayout(
        _ layout: SplitLayoutConfig,
        compiledShader: CompiledShader? = nil,
        contentForChannel: (UUID) -> NSView?
    ) -> Bool {
        let candidateConfigs: [PaneConfig]
        if let rootNode = layout.rootNode {
            let treeConfigs = Self.flattenPaneConfigs(from: rootNode)
            candidateConfigs = treeConfigs.isEmpty ? layout.panes : treeConfigs
        } else {
            candidateConfigs = layout.panes
        }

        var restored: [(config: PaneConfig, content: NSView)] = []
        var paneIDs: Set<UUID> = []
        var channelIDs: Set<UUID> = []

        for config in candidateConfigs where restored.count < 4 {
            guard let content = contentForChannel(config.channelId),
                  !paneIDs.contains(config.paneId),
                  !channelIDs.contains(config.channelId) else { continue }
            paneIDs.insert(config.paneId)
            channelIDs.insert(config.channelId)
            restored.append((config, content))
        }
        guard !restored.isEmpty else { return false }

        clearContent()
        var panesByID: [UUID: SplitPaneView] = [:]
        for entry in restored {
            let pane = createPane(id: entry.config.paneId)
            pane.channelId = entry.config.channelId
            pane.showContent(entry.content, compiledShader: compiledShader)
            panesByID[entry.config.paneId] = pane
        }

        if let rootNode = layout.rootNode,
           let prunedNode = Self.pruneNode(rootNode, validPaneIDs: paneIDs),
           restored.count > 1,
           let rootView = buildViewTree(from: prunedNode, panesByID: panesByID) as? NSSplitView {
            rootView.frame = bounds
            pinToEdges(rootView)
            rootSplitView = rootView
            layoutSubtreeIfNeeded()
            Self.distributeTreeSpansRecursively(in: rootView)
            layoutSubtreeIfNeeded()
        } else {
            installPaneHierarchy()
        }

        let restoredPaneIDs = Set(restored.map { $0.config.paneId })
        setActivePane(
            layout.activePaneId.flatMap { restoredPaneIDs.contains($0) ? $0 : nil }
                ?? restored[0].config.paneId
        )
        return true
    }

    private static func pruneNode(_ node: SplitLayoutNode, validPaneIDs: Set<UUID>) -> SplitLayoutNode? {
        switch node {
        case .pane(let config):
            return validPaneIDs.contains(config.paneId) ? .pane(config) : nil
        case .split(let isVertical, let children):
            let kept = children.compactMap { pruneNode($0, validPaneIDs: validPaneIDs) }
            if kept.isEmpty { return nil }
            if kept.count == 1 { return kept[0] }
            return .split(isVertical: isVertical, children: kept)
        }
    }

    private func buildViewTree(from node: SplitLayoutNode, panesByID: [UUID: SplitPaneView]) -> NSView? {
        switch node {
        case .pane(let config):
            return panesByID[config.paneId]
        case .split(let isVertical, let children):
            let childViews = children.compactMap { buildViewTree(from: $0, panesByID: panesByID) }
            if childViews.isEmpty { return nil }
            if childViews.count == 1 { return childViews[0] }
            return Self.makeSplitView(isVertical: isVertical, arranging: childViews)
        }
    }

    private static func distributeEqualSpans(in splitView: NSSplitView) {
        let count = splitView.arrangedSubviews.count
        guard count > 1 else { return }
        let total = splitView.isVertical ? splitView.bounds.width : splitView.bounds.height
        let dividerThickness = splitView.dividerThickness
        let available = max(0, total - dividerThickness * CGFloat(count - 1))
        guard available > 0 else { return }
        let unit = available / CGFloat(count)
        var cursor: CGFloat = 0
        for index in 0..<(count - 1) {
            cursor += unit
            splitView.setPosition(cursor, ofDividerAt: index)
            cursor += dividerThickness
        }
    }

    private static func distributeTreeSpansRecursively(in splitView: NSSplitView) {
        distributeEqualSpans(in: splitView)
        splitView.layoutSubtreeIfNeeded()
        for child in splitView.arrangedSubviews {
            if let childSplit = child as? NSSplitView {
                distributeTreeSpansRecursively(in: childSplit)
            }
        }
    }

    private func createPane(id: UUID = UUID()) -> SplitPaneView {
        let pane = SplitPaneView(paneId: id)
        pane.paneDelegate = self
        pane.skinContext = skinContext
        panes.append(pane)
        return pane
    }

    private func installPaneHierarchy() {
        guard let first = panes.first else { return }
        if panes.count == 1 {
            first.translatesAutoresizingMaskIntoConstraints = false
            addSubview(first)
            NSLayoutConstraint.activate([
                first.topAnchor.constraint(equalTo: topAnchor),
                first.bottomAnchor.constraint(equalTo: bottomAnchor),
                first.leadingAnchor.constraint(equalTo: leadingAnchor),
                first.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
            return
        }

        let splitView = Self.makeSplitView(isVertical: true, arranging: panes)
        splitView.frame = bounds
        pinToEdges(splitView)
        rootSplitView = splitView
        layoutSubtreeIfNeeded()
        Self.distributeEqualSpans(in: splitView)
        layoutSubtreeIfNeeded()
    }

    // MARK: - SplitPaneViewDelegate

    func splitPaneViewDidClick(_ pane: SplitPaneView) {
        setActivePane(pane.paneId)
    }
}
