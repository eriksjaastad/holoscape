import AppKit
import XCTest
@testable import Holoscape

final class SplitPaneManagerTests: XCTestCase {
    @MainActor
    func testFirstAndNestedSplitOrientationAndCollapse() {
        let manager = SplitPaneManager(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = manager
        defer { window.close() }

        manager.showContent(NSView(), channelId: UUID())
        window.layoutIfNeeded()
        XCTAssertEqual(manager.paneCount, 1)

        manager.splitHorizontal()
        window.layoutIfNeeded()
        XCTAssertEqual(manager.paneCount, 2)
        let rootSplit = manager.subviews.compactMap { $0 as? NSSplitView }.first
        XCTAssertNotNil(rootSplit)
        XCTAssertEqual(rootSplit?.isVertical, true)
        XCTAssertEqual(rootSplit?.arrangedSubviews.count, 2)

        manager.splitVertical()
        XCTAssertEqual(manager.paneCount, 3)
        window.layoutIfNeeded()
        let nestedSplit = rootSplit?.arrangedSubviews.compactMap { $0 as? NSSplitView }.first
        XCTAssertNotNil(nestedSplit)
        XCTAssertEqual(nestedSplit?.isVertical, false)
        XCTAssertEqual(nestedSplit?.arrangedSubviews.count, 2)
        if let rootSplit, let nestedSplit {
            let sibling = rootSplit.arrangedSubviews.first { $0 !== nestedSplit }
            XCTAssertGreaterThan(sibling?.frame.width ?? 0, 300)
            XCTAssertGreaterThan(nestedSplit.frame.width, 300)
            XCTAssertGreaterThan(nestedSplit.frame.height, 500)
            for child in nestedSplit.arrangedSubviews {
                XCTAssertGreaterThan(child.frame.width, 300)
                XCTAssertGreaterThan(child.frame.height, 200)
            }
        }

        manager.closeActivePane()
        XCTAssertEqual(manager.paneCount, 2)
        XCTAssertTrue(rootSplit?.arrangedSubviews.allSatisfy { $0 is SplitPaneView } ?? false)
        XCTAssertEqual(rootSplit?.arrangedSubviews.count, 2)

        manager.closeActivePane()
        XCTAssertEqual(manager.paneCount, 1)
        XCTAssertTrue(manager.subviews.compactMap { $0 as? NSSplitView }.isEmpty)
    }

    @MainActor
    func testSameAxisSplitAndNestedTreeExportRestorePreserveGeometryAndOrder() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let manager = SplitPaneManager(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        window.contentView = manager
        defer { window.close() }

        let c1 = UUID()
        let c2 = UUID()
        let c3 = UUID()
        let c4 = UUID()

        manager.showContent(NSView(), channelId: c1)
        manager.splitHorizontal()
        manager.showContent(NSView(), channelId: c2)
        window.layoutIfNeeded()

        // Same-axis horizontal split of the active right pane
        manager.splitHorizontal()
        manager.showContent(NSView(), channelId: c3)
        window.layoutIfNeeded()

        let rootSplit = manager.subviews.compactMap { $0 as? NSSplitView }.first
        XCTAssertEqual(rootSplit?.arrangedSubviews.count, 3)
        for child in rootSplit?.arrangedSubviews ?? [] {
            XCTAssertGreaterThan(child.frame.width, 150, "Same-axis split must allocate usable width")
            XCTAssertGreaterThan(child.frame.height, 500)
        }

        // Opposite-axis vertical split of the middle pane (`c2`)
        if let middlePane = (rootSplit?.arrangedSubviews[1]) as? SplitPaneView {
            manager.setActivePane(middlePane.paneId)
        }
        manager.splitVertical()
        manager.showContent(NSView(), channelId: c4)
        window.layoutIfNeeded()
        XCTAssertEqual(manager.paneCount, 4)

        let exported = manager.exportLayout()
        XCTAssertEqual(exported.panes.map(\.channelId), [c1, c2, c4, c3])

        let restoredManager = SplitPaneManager(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        window.contentView = restoredManager
        XCTAssertTrue(restoredManager.restoreLayout(exported) { _ in NSView() })
        window.layoutIfNeeded()

        let restoredRoot = restoredManager.subviews.compactMap { $0 as? NSSplitView }.first
        XCTAssertEqual(restoredRoot?.isVertical, true)
        XCTAssertEqual(restoredRoot?.arrangedSubviews.count, 3)
        let restoredNested = restoredRoot?.arrangedSubviews[1] as? NSSplitView
        XCTAssertNotNil(restoredNested)
        XCTAssertEqual(restoredNested?.isVertical, false)
        XCTAssertEqual(restoredNested?.arrangedSubviews.count, 2)
        for child in restoredNested?.arrangedSubviews ?? [] {
            XCTAssertGreaterThan(child.frame.width, 150)
            XCTAssertGreaterThan(child.frame.height, 200)
        }
        XCTAssertEqual(restoredManager.exportLayout().panes.map(\.channelId), [c1, c2, c4, c3])
    }
}
