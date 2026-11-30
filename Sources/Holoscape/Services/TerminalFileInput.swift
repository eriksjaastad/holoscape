import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Converts file and bitmap pasteboard payloads into terminal-safe path input.
///
/// File URLs keep their original location. Bitmap-only clipboard payloads (for
/// example, a macOS screenshot copied with Control) are persisted under the
/// process temporary directory so shell and agent CLIs receive a real path.
@MainActor
struct TerminalFileInput {
    /// Display metadata for a shell-quoted file attachment detected in composer text.
    struct AttachedFileBadge: Equatable {
        let path: String
        let fileName: String
        let isImage: Bool

        var displayLabel: String {
            "\(isImage ? "🖼" : "📎") \(fileName)"
        }
    }

    /// An attachment badge paired with its UTF-16 range inside the composer string.
    struct AttachedFileMatch: Equatable {
        let badge: AttachedFileBadge
        let range: NSRange
    }

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "webp", "gif", "tiff", "tif", "bmp", "svg",
    ]

    static let imageType = NSPasteboard.PasteboardType("public.image")
    static let readableTypes: [NSPasteboard.PasteboardType] = [
        .fileURL,
        imageType,
        .png,
        .tiff,
        NSPasteboard.PasteboardType(UTType.jpeg.identifier),
        NSPasteboard.PasteboardType(UTType.heic.identifier),
        NSPasteboard.PasteboardType(UTType.webP.identifier),
        NSPasteboard.PasteboardType(UTType.gif.identifier),
    ]

    /// Returns whether the pasteboard contains any file URL or image payload accepted on drop/paste.
    static func canAccept(from pasteboard: NSPasteboard) -> Bool {
        if !fileURLs(from: pasteboard).isEmpty {
            return true
        }
        if pasteboard.availableType(from: [imageType, .png, .tiff]) != nil {
            return true
        }
        for type in pasteboard.types ?? [] {
            if let uniformType = UTType(type.rawValue),
               uniformType.conforms(to: .image) {
                return true
            }
        }
        return false
    }

    /// Pads inserted shell-quoted attachment text with spaces when adjacent to non-whitespace characters.
    static func paddedInsertionText(
        _ text: String,
        in existingText: String,
        replacementRange: NSRange
    ) -> String {
        let nsText = existingText as NSString
        let clampedLocation = min(max(0, replacementRange.location), nsText.length)
        let clampedEnd = min(
            max(clampedLocation, replacementRange.location + replacementRange.length),
            nsText.length
        )

        var needsLeadingSpace = false
        if clampedLocation > 0,
           let scalar = UnicodeScalar(nsText.character(at: clampedLocation - 1)) {
            needsLeadingSpace = !CharacterSet.whitespacesAndNewlines.contains(scalar)
        }

        var needsTrailingSpace = false
        if clampedEnd < nsText.length,
           let scalar = UnicodeScalar(nsText.character(at: clampedEnd)) {
            needsTrailingSpace = !CharacterSet.whitespacesAndNewlines.contains(scalar)
        }

        let prefix = needsLeadingSpace ? " " : ""
        let suffix = needsTrailingSpace ? " " : ""
        return "\(prefix)\(text)\(suffix)"
    }

    /// Extracts display badges for all shell-quoted absolute file paths in `text`.
    static func attachedFileBadges(in text: String) -> [AttachedFileBadge] {
        attachedFileMatches(in: text).map(\.badge)
    }

    /// Scans `text` for single-quoted absolute file path tokens and returns each match with its `NSRange`.
    static func attachedFileMatches(in text: String) -> [AttachedFileMatch] {
        var matches: [AttachedFileMatch] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard text[index] == "'" else {
                index = text.index(after: index)
                continue
            }
            let tokenStart = index
            var cursor = text.index(after: index)
            guard cursor < text.endIndex, text[cursor] == "/" else {
                index = text.index(after: index)
                continue
            }
            var path = ""
            var closed = false
            while cursor < text.endIndex {
                if text[cursor] == "'" {
                    let afterQuote = text.index(after: cursor)
                    if text[afterQuote...].hasPrefix("\\''") {
                        path.append("'")
                        cursor = text.index(afterQuote, offsetBy: 3)
                        continue
                    }
                    closed = true
                    cursor = afterQuote
                    break
                }
                path.append(text[cursor])
                cursor = text.index(after: cursor)
            }
            guard closed, path.count > 1 else {
                index = text.index(after: tokenStart)
                continue
            }
            let url = URL(fileURLWithPath: path)
            let fileName = url.lastPathComponent
            guard !fileName.isEmpty, fileName != "/" else {
                index = cursor
                continue
            }
            let ext = url.pathExtension.lowercased()
            let badge = AttachedFileBadge(
                path: path,
                fileName: fileName,
                isImage: imageExtensions.contains(ext)
            )
            matches.append(
                AttachedFileMatch(
                    badge: badge,
                    range: NSRange(tokenStart..<cursor, in: text)
                )
            )
            index = cursor
        }
        return matches
    }

    /// Computes the range to delete when removing an attachment token so one
    /// adjacent separating space is cleaned up without collapsing newlines.
    static func removalRange(forAttachmentAt tokenRange: NSRange, in text: String) -> NSRange? {
        let nsText = text as NSString
        guard tokenRange.location != NSNotFound,
              tokenRange.location >= 0,
              NSMaxRange(tokenRange) <= nsText.length else {
            return nil
        }
        var start = tokenRange.location
        var end = NSMaxRange(tokenRange)
        let isHorizontalSpace: (unichar) -> Bool = { $0 == 0x20 || $0 == 0x09 }

        if end < nsText.length, isHorizontalSpace(nsText.character(at: end)) {
            end += 1
        } else if start > 0, isHorizontalSpace(nsText.character(at: start - 1)) {
            start -= 1
        }
        return NSRange(location: start, length: end - start)
    }

    static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true,
        ]
        return (pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [NSURL] ?? [])
            .map { $0 as URL }
            .filter(\.isFileURL)
    }

    static func shellQuotedPaths(_ urls: [URL]) -> String {
        urls.map { shellQuote($0.path) }.joined(separator: " ")
    }

    static func inputText(
        from pasteboard: NSPasteboard,
        imageDirectory: URL = defaultImageDirectory
    ) throws -> String? {
        let urls = fileURLs(from: pasteboard)
        if !urls.isEmpty {
            return shellQuotedPaths(urls)
        }

        if let png = pasteboard.data(forType: .png) {
            return shellQuotedPaths([
                try persistImageData(png, fileExtension: "png", in: imageDirectory),
            ])
        }

        if let tiff = pasteboard.data(forType: .tiff),
           let bitmap = NSBitmapImageRep(data: tiff),
           let png = bitmap.representation(using: .png, properties: [:]) {
            return shellQuotedPaths([
                try persistImageData(png, fileExtension: "png", in: imageDirectory),
            ])
        }

        if let imageData = genericImageData(from: pasteboard),
           let image = NSImage(data: imageData),
           let tiff = image.tiffRepresentation,
           let bitmap = NSBitmapImageRep(data: tiff),
           let png = bitmap.representation(using: .png, properties: [:]) {
            return shellQuotedPaths([
                try persistImageData(png, fileExtension: "png", in: imageDirectory),
            ])
        }

        return nil
    }

    private static func genericImageData(from pasteboard: NSPasteboard) -> Data? {
        for type in pasteboard.types ?? [] {
            guard let uniformType = UTType(type.rawValue),
                  uniformType.conforms(to: .image),
                  let data = pasteboard.data(forType: type) else {
                continue
            }
            return data
        }
        return nil
    }

    static func persistImageData(
        _ data: Data,
        fileExtension: String,
        in directory: URL
    ) throws -> URL {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let url = directory
            .appendingPathComponent("pasted-image-\(UUID().uuidString)")
            .appendingPathExtension(fileExtension)
        try data.write(to: url, options: [.atomic])
        return url
    }

    private static var defaultImageDirectory: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("Holoscape", isDirectory: true)
            .appendingPathComponent("Pasted Images", isDirectory: true)
    }

    private static func shellQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    /// Decodes an EXIF-oriented thumbnail capped at `maxPixelSize` for the file at `path`.
    static func thumbnailImage(forPath path: String, maxPixelSize: Int = 48) -> NSImage? {
        guard !path.isEmpty, maxPixelSize > 0 else { return nil }
        let url = URL(fileURLWithPath: path)
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}
