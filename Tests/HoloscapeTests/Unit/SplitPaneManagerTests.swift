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
}
