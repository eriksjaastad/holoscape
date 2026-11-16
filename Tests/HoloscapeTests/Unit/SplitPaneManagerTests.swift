import AppKit
import XCTest
@testable import Holoscape

final class SplitPaneManagerTests: XCTestCase {
    @MainActor
    func testFirstAndNestedSplitOrientationAndCollapse() {
        let manager = SplitPaneManager(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        manager.showContent(NSView(), channelId: UUID())
        XCTAssertEqual(manager.paneCount, 1)

        manager.splitHorizontal()
        XCTAssertEqual(manager.paneCount, 2)
        let rootSplit = manager.subviews.compactMap { $0 as? NSSplitView }.first
        XCTAssertNotNil(rootSplit)
        XCTAssertEqual(rootSplit?.isVertical, true)
        XCTAssertEqual(rootSplit?.arrangedSubviews.count, 2)

        manager.splitVertical()
        XCTAssertEqual(manager.paneCount, 3)
        let nestedSplit = rootSplit?.arrangedSubviews.compactMap { $0 as? NSSplitView }.first
        XCTAssertNotNil(nestedSplit)
        XCTAssertEqual(nestedSplit?.isVertical, false)
        XCTAssertEqual(nestedSplit?.arrangedSubviews.count, 2)

        manager.closeActivePane()
        XCTAssertEqual(manager.paneCount, 2)
        XCTAssertTrue(rootSplit?.arrangedSubviews.allSatisfy { $0 is SplitPaneView } ?? false)
        XCTAssertEqual(rootSplit?.arrangedSubviews.count, 2)

        manager.closeActivePane()
        XCTAssertEqual(manager.paneCount, 1)
        XCTAssertTrue(manager.subviews.compactMap { $0 as? NSSplitView }.isEmpty)
    }
}
