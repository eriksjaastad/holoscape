import AppKit
import SwiftTerm
import XCTest
@testable import Holoscape

@MainActor
final class ChannelOutputSearchModelTests: XCTestCase {
    func testTextStorageSearchReturnsOrderedCaseInsensitiveMatches() {
        let storage = NSTextStorage(string: "Alpha beta ALPHA alpha")
        let model = ChannelOutputSearchModel(source: .textStorage(storage))

        model.update(query: "alpha", caseInsensitive: true)

        XCTAssertEqual(model.matches.map(\.range), [
            NSRange(location: 0, length: 5),
            NSRange(location: 11, length: 5),
            NSRange(location: 17, length: 5),
        ])
        XCTAssertEqual(model.currentMatch, model.matches[0])

        model.update(query: "alpha", caseInsensitive: false)
        XCTAssertEqual(model.matches.map(\.range), [
            NSRange(location: 17, length: 5),
        ])
    }

    func testNextAndPreviousWrapAround() {
        let storage = NSTextStorage(string: "cat dog cat")
        let model = ChannelOutputSearchModel(source: .textStorage(storage))
        model.update(query: "cat", caseInsensitive: false)

        XCTAssertEqual(model.currentMatch?.range.location, 0)
        XCTAssertEqual(model.next()?.range.location, 8)
        XCTAssertEqual(model.next()?.range.location, 0)
        XCTAssertEqual(model.previous()?.range.location, 8)
    }

    func testEmptyQueryReturnsNoMatches() {
        let model = ChannelOutputSearchModel(
            source: .textStorage(NSTextStorage(string: "content"))
        )

        model.update(query: "", caseInsensitive: true)

        XCTAssertTrue(model.matches.isEmpty)
        XCTAssertNil(model.currentMatch)
        XCTAssertNil(model.next())
        XCTAssertNil(model.previous())
    }

    func testRefreshFindsNewTextStorageOutput() {
        let storage = NSTextStorage(string: "first needle")
        let model = ChannelOutputSearchModel(source: .textStorage(storage))
        model.update(query: "needle", caseInsensitive: false)
        XCTAssertEqual(model.matches.count, 1)

        storage.append(NSAttributedString(string: "\nsecond needle"))
        model.refresh()

        XCTAssertEqual(model.matches.count, 2)
        XCTAssertEqual(model.matches.map(\.range.location), [6, 20])
    }

    func testTerminalSearchIncludesScrollbackAndRefreshesAfterOutput() {
        let terminal = HoloscapeTerminalView(
            frame: NSRect(x: 0, y: 0, width: 320, height: 120),
            options: TerminalOptions(cols: 16, rows: 2, scrollback: 100)
        )
        terminal.feed(text: "old needle\r\n")
        for index in 0..<24 {
            terminal.feed(text: "filler \(index)\r\n")
        }
        terminal.feed(text: "visible needle")
        let model = ChannelOutputSearchModel(source: .terminal(terminal))

        model.update(query: "needle", caseInsensitive: false)

        XCTAssertEqual(model.matches.count, 2)
        XCTAssertTrue(model.snapshot.contains("old needle"))
        XCTAssertTrue(model.snapshot.contains("visible needle"))

        terminal.feed(text: "\r\nlatest needle")
        terminal.scrollUp(lines: 4)
        model.refresh()

        XCTAssertEqual(model.matches.count, 3)
        XCTAssertTrue(model.snapshot.contains("latest needle"))
    }
}
