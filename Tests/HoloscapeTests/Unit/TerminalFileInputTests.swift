import AppKit
import SwiftTerm
import XCTest
@testable import Holoscape

@MainActor
final class TerminalFileInputTests: XCTestCase {
    func testShellQuotedPathsProtectWhitespaceAndSingleQuotes() {
        let urls = [
            URL(fileURLWithPath: "/tmp/screenshot one.png"),
            URL(fileURLWithPath: "/tmp/Erik's image.png"),
        ]

        XCTAssertEqual(
            TerminalFileInput.shellQuotedPaths(urls),
            "'/tmp/screenshot one.png' '/tmp/Erik'\\''s image.png'"
        )
    }

    func testFileURLsUsesOnlyFileURLPasteboardEntries() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("TerminalFileInputTests-\(UUID().uuidString)"))
        pasteboard.clearContents()
        let fileURL = URL(fileURLWithPath: "/tmp/example.png") as NSURL
        let remoteURL = NSURL(string: "https://example.com/image.png")!
        XCTAssertTrue(pasteboard.writeObjects([fileURL, remoteURL]))

        XCTAssertEqual(TerminalFileInput.fileURLs(from: pasteboard), [fileURL as URL])
    }

    func testPersistPNGCreatesUniqueFileWithOriginalBytes() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TerminalFileInputTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bytes = Data([0x89, 0x50, 0x4E, 0x47])

        let first = try TerminalFileInput.persistImageData(
            bytes,
            fileExtension: "png",
            in: directory
        )
        let second = try TerminalFileInput.persistImageData(
            bytes,
            fileExtension: "png",
            in: directory
        )

        XCTAssertEqual(try Data(contentsOf: first), bytes)
        XCTAssertEqual(first.pathExtension, "png")
        XCTAssertNotEqual(first, second)
    }

    func testBitmapPasteboardPersistsImageAndReturnsQuotedPath() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("TerminalFileInputTests-\(UUID().uuidString)"))
        pasteboard.clearContents()
        let bytes = Data([0x89, 0x50, 0x4E, 0x47])
        XCTAssertTrue(pasteboard.setData(bytes, forType: .png))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TerminalFileInputTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let input = try XCTUnwrap(
            TerminalFileInput.inputText(from: pasteboard, imageDirectory: directory)
        )
        XCTAssertTrue(input.hasPrefix("'"))
        XCTAssertTrue(input.hasSuffix(".png'"))
        let path = String(input.dropFirst().dropLast())
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), bytes)
    }

    func testPublicImageOnlyPasteboardIsConvertedToPNGPath() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("TerminalFileInputTests-\(UUID().uuidString)"))
        pasteboard.clearContents()
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 1,
            pixelsHigh: 1,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 4,
            bitsPerPixel: 32
        )!
        let sourcePNG = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        XCTAssertTrue(pasteboard.setData(sourcePNG, forType: TerminalFileInput.imageType))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TerminalFileInputTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let input = try XCTUnwrap(
            TerminalFileInput.inputText(from: pasteboard, imageDirectory: directory)
        )
        let path = String(input.dropFirst().dropLast())
        XCTAssertEqual(URL(fileURLWithPath: path).pathExtension, "png")
        XCTAssertNotNil(NSImage(contentsOfFile: path))
    }

    func testTerminalViewInsertsDroppedFilePathAsInputWithoutNewline() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("TerminalFileInputTests-\(UUID().uuidString)"))
        pasteboard.clearContents()
        let fileURL = URL(fileURLWithPath: "/tmp/screenshot one.png") as NSURL
        XCTAssertTrue(pasteboard.writeObjects([fileURL]))
        let terminal = CapturingTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))

        XCTAssertTrue(terminal.insertFileInput(from: pasteboard))
        XCTAssertEqual(String(decoding: terminal.sentBytes, as: UTF8.self), "'/tmp/screenshot one.png'")
    }

    func testCanAcceptRecognizesImageConformersAndRejectsPlainText() {
        let jpegPasteboard = NSPasteboard(name: NSPasteboard.Name("TerminalFileInputTests-\(UUID().uuidString)"))
        jpegPasteboard.clearContents()
        let jpegType = NSPasteboard.PasteboardType("public.jpeg")
        XCTAssertTrue(jpegPasteboard.setData(Data([0xFF, 0xD8, 0xFF]), forType: jpegType))
        XCTAssertTrue(TerminalFileInput.canAccept(from: jpegPasteboard))

        let textPasteboard = NSPasteboard(name: NSPasteboard.Name("TerminalFileInputTests-\(UUID().uuidString)"))
        textPasteboard.clearContents()
        XCTAssertTrue(textPasteboard.setString("plain text", forType: .string))
        XCTAssertFalse(TerminalFileInput.canAccept(from: textPasteboard))
    }

    func testPaddedInsertionTextAddsSeparatingSpacesAroundNonWhitespace() {
        XCTAssertEqual(
            TerminalFileInput.paddedInsertionText("'/tmp/a.png'", in: "open", replacementRange: NSRange(location: 4, length: 0)),
            " '/tmp/a.png'"
        )
        XCTAssertEqual(
            TerminalFileInput.paddedInsertionText("'/tmp/a.png'", in: "open ", replacementRange: NSRange(location: 5, length: 0)),
            "'/tmp/a.png'"
        )
        XCTAssertEqual(
            TerminalFileInput.paddedInsertionText("'/tmp/a.png'", in: "open--flag", replacementRange: NSRange(location: 4, length: 0)),
            " '/tmp/a.png' "
        )
    }

    func testAttachmentMatchesAndRemovalRangeCleanWhitespaceWithUnicodePrefix() throws {
        let draft = "📸 '/tmp/a.png' '/tmp/b.png'"
        let matches = TerminalFileInput.attachedFileMatches(in: draft)
        XCTAssertEqual(matches.count, 2)

        let firstRemoval = try XCTUnwrap(TerminalFileInput.removalRange(forAttachmentAt: matches[0].range, in: draft))
        let afterFirst = (draft as NSString).replacingCharacters(in: firstRemoval, with: "")
        XCTAssertEqual(afterFirst, "📸 '/tmp/b.png'")

        let secondMatches = TerminalFileInput.attachedFileMatches(in: afterFirst)
        let secondRemoval = try XCTUnwrap(TerminalFileInput.removalRange(forAttachmentAt: secondMatches[0].range, in: afterFirst))
        XCTAssertEqual((afterFirst as NSString).replacingCharacters(in: secondRemoval, with: ""), "📸")
    }

    func testThumbnailImageDownscalesRealPNGAndReturnsNilWhenMissing() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TerminalFileInputThumb-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("wide.png")
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 64,
            pixelsHigh: 32,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 256,
            bitsPerPixel: 32
        )!
        let pngData = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try pngData.write(to: url)

        let thumb = try XCTUnwrap(TerminalFileInput.thumbnailImage(forPath: url.path, maxPixelSize: 24))
        XCTAssertLessThanOrEqual(max(thumb.size.width, thumb.size.height), 24)
        XCTAssertNil(TerminalFileInput.thumbnailImage(forPath: dir.appendingPathComponent("absent.png").path))
    }
}

@MainActor
private final class CapturingTerminalView: HoloscapeTerminalView {
    var sentBytes: [UInt8] = []

    override func send(source: TerminalView, data: ArraySlice<UInt8>) {
        sentBytes.append(contentsOf: data)
    }
}
