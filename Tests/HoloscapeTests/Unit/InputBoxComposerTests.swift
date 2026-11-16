import AppKit
import XCTest
@testable import Holoscape

@MainActor
final class InputBoxComposerTests: XCTestCase {
    func testDefaultComposerUsesReadableNativeTypographyAndInsets() throws {
        let view = InputBoxView(frame: NSRect(x: 0, y: 0, width: 400, height: 80))
        let font = try XCTUnwrap(view.font)

        XCTAssertFalse(font.fontDescriptor.symbolicTraits.contains(.monoSpace))
        XCTAssertEqual(font.pointSize, 14)
        XCTAssertGreaterThanOrEqual(view.textContainerInset.width, 12)
        XCTAssertGreaterThanOrEqual(view.textContainerInset.height, 10)
        XCTAssertGreaterThanOrEqual(view.defaultParagraphStyle?.minimumLineHeight ?? 0, 20)
    }

    func testEnterSubmitsExactTextAndClearsDraft() {
        let spy = InputBoxDelegateSpy()
        let view = InputBoxView(frame: NSRect(x: 0, y: 0, width: 400, height: 80))
        view.inputDelegate = spy
        view.string = "printf 'x'  \nsecond line  "

        view.keyDown(with: keyEvent(keyCode: 36, characters: "\r"))
        spy.finishSubmission()

        XCTAssertEqual(spy.submissions, ["printf 'x'  \nsecond line  "])
        XCTAssertEqual(view.string, "")
        XCTAssertEqual(spy.drafts.last, "")
    }

    func testKeypadEnterSubmitsExactText() {
        let spy = InputBoxDelegateSpy()
        let view = InputBoxView(frame: NSRect(x: 0, y: 0, width: 400, height: 80))
        view.inputDelegate = spy
        view.string = "echo keypad"

        view.keyDown(with: keyEvent(keyCode: 76, characters: "\r"))
        spy.finishSubmission()

        XCTAssertEqual(spy.submissions, ["echo keypad"])
        XCTAssertEqual(view.string, "")
    }

    func testRejectedSubmissionPreservesDraft() {
        let spy = InputBoxDelegateSpy()
        spy.acceptsSubmissions = false
        let view = InputBoxView(frame: NSRect(x: 0, y: 0, width: 400, height: 80))
        view.inputDelegate = spy
        view.string = "not ready"

        view.keyDown(with: keyEvent(keyCode: 36, characters: "\r"))
        spy.finishSubmission()

        XCTAssertEqual(spy.submissions, ["not ready"])
        XCTAssertEqual(view.string, "not ready")
    }

    func testEnterRejectsWhitespaceOnlyDraft() {
        let spy = InputBoxDelegateSpy()
        let view = InputBoxView(frame: .zero)
        view.inputDelegate = spy
        view.string = "  \n\t"

        view.keyDown(with: keyEvent(keyCode: 36, characters: "\r"))

        XCTAssertTrue(spy.submissions.isEmpty)
        XCTAssertEqual(view.string, "  \n\t")
    }

    func testReturnDoesNotSubmitWhileIMEHasMarkedText() {
        let spy = InputBoxDelegateSpy()
        let view = MarkedTextInputBoxView(frame: NSRect(x: 0, y: 0, width: 400, height: 80))
        view.inputDelegate = spy
        view.reportsMarkedText = true

        view.keyDown(with: keyEvent(keyCode: 36, characters: "\r"))

        XCTAssertTrue(spy.submissions.isEmpty)
    }

    func testNativeUndoRevertsComposerEdit() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let view = InputBoxView(frame: NSRect(x: 0, y: 0, width: 400, height: 80))
        window.contentView?.addSubview(view)
        XCTAssertTrue(window.makeFirstResponder(view))

        view.insertText("hello", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(view.string, "hello")

        view.undoManager?.undo()

        XCTAssertEqual(view.string, "")
    }

    func testProgrammaticDraftReplacementClearsPriorUndoActions() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let view = InputBoxView(frame: NSRect(x: 0, y: 0, width: 400, height: 80))
        window.contentView?.addSubview(view)
        XCTAssertTrue(window.makeFirstResponder(view))
        view.insertText("alpha", replacementRange: NSRange(location: 0, length: 0))

        view.replaceComposerText("beta")
        view.undoManager?.undo()

        XCTAssertEqual(view.string, "beta")
    }

    func testHistoryOnlyInterceptsAtDocumentEdgesAndRestoresDraft() {
        let spy = InputBoxDelegateSpy()
        let view = InputBoxView(frame: .zero)
        view.inputDelegate = spy
        view.string = "first\nsecond"
        view.setSelectedRange(NSRange(location: 3, length: 0))

        view.keyDown(with: keyEvent(keyCode: 126))
        XCTAssertEqual(spy.previousRequests, 0)

        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.keyDown(with: keyEvent(keyCode: 126))
        XCTAssertEqual(spy.previousRequests, 1)

        view.setHistoryText("older")
        view.restoreDraftAfterHistory()
        XCTAssertEqual(view.string, "first\nsecond")
    }

    func testFilePasteInsertsQuotedPathIntoDraftWithoutSubmitting() throws {
        let spy = InputBoxDelegateSpy()
        let view = InputBoxView(frame: .zero)
        view.inputDelegate = spy
        view.string = "open "
        view.setSelectedRange(NSRange(location: 5, length: 0))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("composer file.txt")
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([url as NSURL]))

        XCTAssertTrue(view.insertFileInput(from: pasteboard))

        XCTAssertEqual(view.string, "open '\(url.path)'")
        XCTAssertTrue(spy.submissions.isEmpty)
    }

    func testFilePastePadsAdjacentNonWhitespaceDraftText() {
        let view = InputBoxView(frame: .zero)
        view.string = "open"
        view.setSelectedRange(NSRange(location: 4, length: 0))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("photo.jpg")
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([url as NSURL]))

        XCTAssertTrue(view.insertFileInput(from: pasteboard))

        XCTAssertEqual(view.string, "open '\(url.path)'")
    }

    func testInputBoxResolvesPlaceholderStyleFromSkinContext() {
        let view = InputBoxView(frame: NSRect(x: 0, y: 0, width: 320, height: 48))
        let placeholderColor = NSColor(srgbRed: 0.4, green: 0.5, blue: 0.6, alpha: 1)
        let placeholderFont = NSFont.systemFont(ofSize: 13)
        let snap = ReactiveUniformSnapshot()
        var surfaces = SkinContext.builtInDefaults(reactive: snap).allResolvedSurfacesForTesting
        surfaces[.inputBoxPlaceholder] = SkinContext.ResolvedSurface(
            fill: .color(.clear), border: nil, corner: .uniform(0),
            padding: .init(), shadow: nil, font: placeholderFont,
            text: .init(color: placeholderColor, shadow: nil),
            animation: nil, states: []
        )

        view.skinContext = SkinContext(surfaces: surfaces, reactive: snap)

        XCTAssertEqual(view.placeholderTextColor, placeholderColor)
        XCTAssertEqual(view.placeholderFont.pointSize, 13, accuracy: 0.01)

        view.skinContext = nil
        XCTAssertEqual(view.placeholderFont.pointSize, 14, accuracy: 0.01)
    }

    func testChannelPlaceholderAndAttachedFileBadgesReflectDraftAttachments() {
        let view = InputBoxView(frame: NSRect(x: 0, y: 0, width: 320, height: 48))
        view.setPlaceholderChannelName("claude-code")
        XCTAssertTrue(view.placeholderString.hasPrefix("Message #claude-code —"))

        view.setPlaceholderChannelName(nil)
        XCTAssertTrue(view.placeholderString.hasPrefix("Message channel —"))

        view.string = "inspect '/tmp/Erik'\\''s shot.heic' and '/tmp/notes.txt'"
        XCTAssertEqual(
            view.attachedFileBadges,
            [
                TerminalFileInput.AttachedFileBadge(
                    path: "/tmp/Erik's shot.heic",
                    fileName: "Erik's shot.heic",
                    isImage: true
                ),
                TerminalFileInput.AttachedFileBadge(
                    path: "/tmp/notes.txt",
                    fileName: "notes.txt",
                    isImage: false
                ),
            ]
        )
        XCTAssertEqual(view.attachedFileBadges.map(\.displayLabel), ["🖼 Erik's shot.heic", "📎 notes.txt"])
    }

    func testAttachmentStripAdjustsTextInsetAndClickRemovesStagedFile() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let spy = InputBoxDelegateSpy()
        let view = InputBoxView(frame: NSRect(x: 0, y: 0, width: 420, height: 80))
        window.contentView?.addSubview(view)
        view.inputDelegate = spy
        XCTAssertEqual(view.textContainerInset.height, 10, accuracy: 0.01)

        view.string = "📸 '/tmp/photo.png' '/tmp/notes.txt' please"

        XCTAssertEqual(view.attachmentBadgeLayouts.count, 2)
        let firstLayout = try XCTUnwrap(view.attachmentBadgeLayouts.first)
        XCTAssertGreaterThan(view.textContainerInset.height, firstLayout.badgeRect.maxY)
        XCTAssertGreaterThan(view.intrinsicContentSize.height, 60)

        let firstWindowPoint = view.convert(NSPoint(x: firstLayout.closeRect.midX, y: firstLayout.closeRect.midY), to: nil)
        view.mouseDown(with: try mouseEvent(type: .leftMouseDown, at: firstWindowPoint, windowNumber: window.windowNumber))
        XCTAssertEqual(view.string, "📸 '/tmp/notes.txt' please")
        XCTAssertEqual(spy.drafts.last, "📸 '/tmp/notes.txt' please")
        XCTAssertEqual(view.attachmentBadgeLayouts.count, 1)
        XCTAssertGreaterThan(view.textContainerInset.height, 10)

        let remainingLayout = try XCTUnwrap(view.attachmentBadgeLayouts.first)
        let secondWindowPoint = view.convert(NSPoint(x: remainingLayout.closeRect.midX, y: remainingLayout.closeRect.midY), to: nil)
        view.mouseDown(with: try mouseEvent(type: .leftMouseDown, at: secondWindowPoint, windowNumber: window.windowNumber))
        XCTAssertEqual(view.string, "📸 please")
        XCTAssertTrue(view.attachmentBadgeLayouts.isEmpty)
        XCTAssertEqual(view.textContainerInset.height, 10, accuracy: 0.01)
    }

    func testAttachmentPillCachesRealPNGThumbnailAndFallsBackWhenMissing() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("InputBoxThumb-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let realURL = tempDir.appendingPathComponent("sample.png")
        try makeTempPNG(width: 32, height: 32, at: realURL)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = InputBoxView(frame: NSRect(x: 0, y: 0, width: 420, height: 80))
        window.contentView?.addSubview(view)
        let missingPath = tempDir.appendingPathComponent("missing.png").path
        view.string = "'\(realURL.path)' '\(missingPath)'"

        XCTAssertEqual(view.attachmentBadgeLayouts.count, 2)
        XCTAssertNotNil(view.attachmentBadgeLayouts[0].thumbnailRect)
        XCTAssertNil(view.attachmentBadgeLayouts[1].thumbnailRect)

        let firstThumb = try XCTUnwrap(view.cachedThumbnail(forPath: realURL.path))
        try FileManager.default.removeItem(at: realURL)
        let cachedThumb = try XCTUnwrap(view.cachedThumbnail(forPath: realURL.path))
        XCTAssertTrue(firstThumb === cachedThumb)
        XCTAssertNil(view.cachedThumbnail(forPath: missingPath))

        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
    }

    func testAttachmentCloseButtonHoverTracksMouseMovedAndMouseExited() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = InputBoxView(frame: NSRect(x: 0, y: 0, width: 420, height: 80))
        window.contentView?.addSubview(view)
        view.string = "'/tmp/sample.png'"

        let layout = try XCTUnwrap(view.attachmentBadgeLayouts.first)
        let insideClose = view.convert(NSPoint(x: layout.closeRect.midX, y: layout.closeRect.midY), to: nil)
        let outsideClose = view.convert(NSPoint(x: layout.badgeRect.maxX + 20, y: layout.badgeRect.midY), to: nil)

        view.mouseMoved(with: try mouseEvent(type: .mouseMoved, at: insideClose, windowNumber: window.windowNumber))
        XCTAssertEqual(view.hoveredCloseBadgeIndex, 0)

        view.mouseMoved(with: try mouseEvent(type: .mouseMoved, at: outsideClose, windowNumber: window.windowNumber))
        XCTAssertNil(view.hoveredCloseBadgeIndex)

        view.mouseMoved(with: try mouseEvent(type: .mouseMoved, at: insideClose, windowNumber: window.windowNumber))
        XCTAssertEqual(view.hoveredCloseBadgeIndex, 0)

        let exitEvent = try XCTUnwrap(
            NSEvent.enterExitEvent(
                with: .mouseExited,
                location: outsideClose,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                trackingNumber: 0,
                userData: nil
            )
        )
        view.mouseExited(with: exitEvent)
        XCTAssertNil(view.hoveredCloseBadgeIndex)
    }

    func testMultiFileDropCachesDistinctThumbnailsRegistersTooltipsAndHandlesOverflow() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("InputBoxMulti-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let urls = ["alpha-photo.png", "beta-photo.png", "gamma-photo.png"].map { tempDir.appendingPathComponent($0) }
        for url in urls {
            try makeTempPNG(width: 24, height: 24, at: url)
        }

        let pasteboard = NSPasteboard(name: NSPasteboard.Name("InputBoxMulti-\(UUID().uuidString)"))
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects(urls.map { $0 as NSURL }))

        let view = InputBoxView(frame: NSRect(x: 0, y: 0, width: 250, height: 80))
        XCTAssertTrue(view.insertFileInput(from: pasteboard))
        XCTAssertEqual(view.attachedFileBadges.count, 3)

        let thumbA = try XCTUnwrap(view.cachedThumbnail(forPath: urls[0].path))
        let thumbB = try XCTUnwrap(view.cachedThumbnail(forPath: urls[1].path))
        XCTAssertFalse(thumbA === thumbB)

        XCTAssertLessThan(view.attachmentBadgeLayouts.count, 3)
        XCTAssertEqual(view.badgeToolTipTags.count, view.attachmentBadgeLayouts.count + 1)

        let firstTag = try XCTUnwrap(view.badgeToolTipTags.first)
        let firstTip = view.view(view, stringForToolTip: firstTag, point: .zero, userData: nil)
        XCTAssertTrue(firstTip.contains("alpha-photo.png"))
        XCTAssertTrue(firstTip.contains(urls[0].path))
        XCTAssertTrue(firstTip.contains("Click × to remove"))

        let overflowTag = try XCTUnwrap(view.badgeToolTipTags.last)
        let overflowTip = view.view(view, stringForToolTip: overflowTag, point: .zero, userData: nil)
        XCTAssertTrue(overflowTip.contains("gamma-photo.png"))
    }

    func testPillColorsResolveFromSkinContextWithReadableContrast() {
        let view = InputBoxView(frame: NSRect(x: 0, y: 0, width: 320, height: 60))
        let snap = ReactiveUniformSnapshot()
        var surfaces = SkinContext.builtInDefaults(reactive: snap).allResolvedSurfacesForTesting
        surfaces[.inputBoxContainer] = SkinContext.ResolvedSurface(
            fill: .color(NSColor(hex: "#0b1414")!),
            border: .init(color: NSColor(hex: "#2bffb8")!, width: 1),
            corner: .uniform(12), padding: .init(), shadow: nil, font: nil,
            text: .init(color: NSColor(hex: "#e3fff6")!, shadow: nil),
            animation: nil, states: []
        )
        surfaces[.inputBoxField] = SkinContext.ResolvedSurface(
            fill: .color(NSColor(hex: "#070c0c")!),
            border: nil, corner: .uniform(8), padding: .init(), shadow: nil, font: nil,
            text: .init(color: NSColor(hex: "#e3fff6")!, shadow: nil),
            animation: nil, states: []
        )
        view.skinContext = SkinContext(surfaces: surfaces, reactive: snap)
        XCTAssertGreaterThanOrEqual(InputBoxView.contrastRatio(between: view.pillTextColor, and: view.pillFillColor), 4.5)

        // Low-contrast preferred text on a light field still resolves to high-contrast ink.
        surfaces[.inputBoxField] = SkinContext.ResolvedSurface(
            fill: .color(NSColor(hex: "#f5f7fa")!),
            border: .init(color: NSColor(hex: "#007aff")!, width: 1),
            corner: .uniform(8), padding: .init(), shadow: nil, font: nil,
            text: .init(color: NSColor(hex: "#e8ecf0")!, shadow: nil),
            animation: nil, states: []
        )
        view.skinContext = SkinContext(surfaces: surfaces, reactive: snap)
        XCTAssertGreaterThanOrEqual(InputBoxView.contrastRatio(between: view.pillTextColor, and: view.pillFillColor), 4.5)
    }

    private func makeTempPNG(width: Int, height: Int, at url: URL) throws {
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: width * 4,
            bitsPerPixel: 32
        )!
        let pngData = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try pngData.write(to: url)
    }

    private func mouseEvent(type: NSEvent.EventType, at location: NSPoint, windowNumber: Int) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.mouseEvent(
                with: type,
                location: location,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0
            )
        )
    }

    private func keyEvent(
        keyCode: UInt16,
        characters: String = "",
        modifiers: NSEvent.ModifierFlags = []
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        )!
    }
}

@MainActor
private final class InputBoxDelegateSpy: InputBoxViewDelegate {
    var submissions: [String] = []
    var acceptsSubmissions = true
    var drafts: [String] = []
    var previousRequests = 0
    var nextRequests = 0
    private var pendingCompletion: (@MainActor (Bool) -> Void)?

    func inputBoxView(
        _ inputBox: InputBoxView,
        didSubmitText text: String,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        submissions.append(text)
        pendingCompletion = completion
    }

    func finishSubmission() {
        let completion = pendingCompletion
        pendingCompletion = nil
        completion?(acceptsSubmissions)
    }

    func inputBoxViewDidRequestPreviousHistory(_ inputBox: InputBoxView) {
        previousRequests += 1
    }

    func inputBoxViewDidRequestNextHistory(_ inputBox: InputBoxView) {
        nextRequests += 1
    }

    func inputBoxView(_ inputBox: InputBoxView, didChangeDraft text: String) {
        drafts.append(text)
    }
}

@MainActor
private final class MarkedTextInputBoxView: InputBoxView {
    var reportsMarkedText = false
    override var hasActiveMarkedText: Bool { reportsMarkedText }
}
