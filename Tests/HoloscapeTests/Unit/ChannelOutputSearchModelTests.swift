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

    func testSearchControllerRoutesShortcutFamily() {
        let controller = ChannelOutputSearchController()

        XCTAssertEqual(controller.handleKey(key: "f", modifiers: [.command]), .open)
        XCTAssertTrue(controller.isPresented)
        XCTAssertEqual(controller.handleKey(key: "return"), .next)
        XCTAssertEqual(controller.handleKey(key: "g", modifiers: [.command]), .next)
        XCTAssertEqual(controller.handleKey(key: "g", modifiers: [.command, .shift]), .previous)
        XCTAssertEqual(controller.handleKey(key: "escape"), .close)
        XCTAssertFalse(controller.isPresented)
    }

    func testSearchControllerKeepsQueryPerChannel() {
        let firstID = UUID()
        let secondID = UUID()
        let controller = ChannelOutputSearchController()
        controller.register(
            channelID: firstID,
            source: .textStorage(NSTextStorage(string: "first needle"))
        )
        controller.register(
            channelID: secondID,
            source: .textStorage(NSTextStorage(string: "second needle"))
        )

        controller.activate(channelID: firstID)
        controller.updateQuery("first")
        controller.activate(channelID: secondID)
        controller.updateQuery("second")

        XCTAssertEqual(controller.activeQuery, "second")
        controller.activate(channelID: firstID)
        XCTAssertEqual(controller.activeQuery, "first")
        XCTAssertEqual(controller.activeModel?.matches.map(\.text), ["first"])
    }

    func testControllerClearsInactiveTerminalHighlightAndRestoresItsSavedMatch() {
        let controller = ChannelOutputSearchController()
        let firstChannel = UUID()
        let secondChannel = UUID()
        let firstTerminal = HoloscapeTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        let secondTerminal = HoloscapeTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        firstTerminal.feed(text: "cat dog cat\r\n")
        secondTerminal.feed(text: "cat\r\n")

        controller.register(channelID: firstChannel, source: .terminal(firstTerminal))
        controller.register(channelID: secondChannel, source: .terminal(secondTerminal))
        controller.activate(channelID: firstChannel)
        controller.present()
        controller.updateQuery("cat")
        _ = controller.next()
        XCTAssertTrue(firstTerminal.selection.active)
        XCTAssertEqual(firstTerminal.selection.start.col, 8)

        controller.activate(channelID: secondChannel)
        XCTAssertFalse(firstTerminal.selection.active)
        controller.updateQuery("cat")
        XCTAssertTrue(secondTerminal.selection.active)
        XCTAssertEqual(secondTerminal.selection.start.col, 0)

        controller.activate(channelID: firstChannel)
        XCTAssertEqual(controller.activeModel?.currentIndex, 1)
        XCTAssertTrue(firstTerminal.selection.active)
        XCTAssertEqual(firstTerminal.selection.start.col, 8)
        XCTAssertFalse(secondTerminal.selection.active)
    }

    func testSearchControllerRefreshesOutputBeforeNavigation() {
        let channelID = UUID()
        let storage = NSTextStorage(string: "needle")
        let controller = ChannelOutputSearchController()
        controller.register(channelID: channelID, source: .textStorage(storage))
        controller.activate(channelID: channelID)
        controller.updateQuery("needle")

        storage.append(NSAttributedString(string: " needle"))

        XCTAssertEqual(controller.next()?.range.location, 7)
        XCTAssertEqual(controller.activeModel?.matches.count, 2)
    }

    func testControllerNavigationSelectsVisibleTextMatches() throws {
        let channelID = UUID()
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
        textView.string = "cat dog cat"
        let controller = ChannelOutputSearchController()
        controller.register(channelID: channelID, source: .textView(textView))
        controller.activate(channelID: channelID)
        controller.present()

        controller.updateQuery("cat")
        XCTAssertEqual(textView.selectedRange(), NSRange(location: 0, length: 3))

        XCTAssertEqual(controller.next()?.range, NSRange(location: 8, length: 3))
        XCTAssertEqual(textView.selectedRange(), NSRange(location: 8, length: 3))

        XCTAssertEqual(controller.previous()?.range, NSRange(location: 0, length: 3))
        XCTAssertEqual(textView.selectedRange(), NSRange(location: 0, length: 3))
    }

    func testTerminalRevealHighlightsMatchAndScrollsItsRowIntoView() {
        let terminal = HoloscapeTerminalView(
            frame: NSRect(x: 0, y: 0, width: 320, height: 120),
            options: TerminalOptions(cols: 20, rows: 3, scrollback: 100)
        )
        terminal.feed(text: "first needle\r\n")
        for index in 0..<12 {
            terminal.feed(text: "filler \(index)\r\n")
        }
        terminal.feed(text: "last needle")
        let bottomOffset = terminal.terminal.buffer.yDisp
        XCTAssertGreaterThan(bottomOffset, 0)

        let controller = ChannelOutputSearchController()
        let channelID = UUID()
        controller.register(channelID: channelID, source: .terminal(terminal))
        controller.activate(channelID: channelID)
        controller.present()
        controller.updateQuery("needle")

        XCTAssertTrue(terminal.selection.active)
        XCTAssertEqual(terminal.selection.start, Position(col: 6, row: 0))
        XCTAssertEqual(terminal.selection.end, Position(col: 12, row: 0))
        XCTAssertEqual(terminal.terminal.buffer.yDisp, 0)

        XCTAssertEqual(controller.next()?.text, "needle")
        XCTAssertTrue(terminal.selection.active)
        XCTAssertEqual(terminal.selection.start.col, 5)
        XCTAssertEqual(terminal.selection.end.col, 11)
        XCTAssertEqual(terminal.selection.end.row, terminal.selection.start.row)
        XCTAssertGreaterThan(terminal.selection.start.row, 0)
        XCTAssertGreaterThan(terminal.terminal.buffer.yDisp, 0)
        XCTAssertEqual(terminal.terminal.buffer.yDisp, bottomOffset)
        XCTAssertGreaterThanOrEqual(
            terminal.selection.start.row,
            terminal.terminal.buffer.yDisp
        )
        XCTAssertLessThan(
            terminal.selection.start.row,
            terminal.terminal.buffer.yDisp + terminal.terminal.rows
        )
    }

    func testTextRevealHighlightsMatchAndScrollsItsRangeIntoView() {
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 240, height: 80))
        scrollView.hasVerticalScroller = true
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 240, height: 2_000))
        textView.isVerticallyResizable = true
        textView.textContainer?.containerSize = NSSize(width: 240, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        let prefix = (0..<80).map { "line \($0)" }.joined(separator: "\n") + "\n"
        textView.string = prefix + "target needle"
        scrollView.documentView = textView
        textView.layoutManager?.ensureLayout(for: textView.textContainer!)
        XCTAssertEqual(scrollView.contentView.bounds.origin.y, 0)

        let controller = ChannelOutputSearchController()
        let channelID = UUID()
        controller.register(channelID: channelID, source: .textView(textView))
        controller.activate(channelID: channelID)
        controller.present()
        controller.updateQuery("needle")

        let expectedRange = (textView.string as NSString).range(of: "needle")
        XCTAssertEqual(textView.selectedRange(), expectedRange)
        XCTAssertGreaterThan(scrollView.contentView.bounds.origin.y, 0)
        let glyphRange = textView.layoutManager!.glyphRange(
            forCharacterRange: expectedRange,
            actualCharacterRange: nil
        )
        let matchRect = textView.layoutManager!.boundingRect(
            forGlyphRange: glyphRange,
            in: textView.textContainer!
        )
        XCTAssertTrue(scrollView.documentVisibleRect.intersects(matchRect))
    }

    func testClosingSearchClearsTerminalAndTextHighlights() {
        let terminal = HoloscapeTerminalView(frame: NSRect(x: 0, y: 0, width: 320, height: 120))
        terminal.feed(text: "cat")
        let terminalController = ChannelOutputSearchController()
        let terminalChannel = UUID()
        terminalController.register(channelID: terminalChannel, source: .terminal(terminal))
        terminalController.activate(channelID: terminalChannel)
        terminalController.present()
        terminalController.updateQuery("cat")
        XCTAssertTrue(terminal.selection.active)

        terminalController.close()

        XCTAssertFalse(terminalController.isPresented)
        XCTAssertFalse(terminal.selection.active)

        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 240, height: 120))
        textView.string = "cat"
        let textController = ChannelOutputSearchController()
        let textChannel = UUID()
        textController.register(channelID: textChannel, source: .textView(textView))
        textController.activate(channelID: textChannel)
        textController.present()
        textController.updateQuery("cat")
        XCTAssertEqual(textView.selectedRange(), NSRange(location: 0, length: 3))

        textController.close()

        XCTAssertFalse(textController.isPresented)
        XCTAssertEqual(textView.selectedRange(), NSRange(location: 0, length: 0))
    }

    func testInactiveControllerDoesNotSnapshotAndCloseReleasesTransientOutput() {
        let channelID = UUID()
        let storage = NSTextStorage(string: String(repeating: "private output ", count: 1_000))
        let controller = ChannelOutputSearchController()
        controller.register(channelID: channelID, source: .textStorage(storage))

        controller.activate(channelID: channelID)
        XCTAssertTrue(controller.activeModel?.snapshot.isEmpty == true)

        controller.present()
        XCTAssertTrue(controller.activeModel?.snapshot.isEmpty == true)
        controller.updateQuery("private")
        XCTAssertFalse(controller.activeModel?.snapshot.isEmpty == true)
        XCTAssertFalse(controller.activeModel?.matches.isEmpty == true)

        controller.close()
        XCTAssertEqual(controller.activeQuery, "private")
        XCTAssertTrue(controller.activeModel?.snapshot.isEmpty == true)
        XCTAssertTrue(controller.activeModel?.matches.isEmpty == true)
        XCTAssertNil(controller.activeModel?.currentIndex)
    }
}
