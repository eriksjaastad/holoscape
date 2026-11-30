import AppKit

@MainActor
enum ChannelOutputSearchSource {
    case terminal(HoloscapeTerminalView)
    case textStorage(NSTextStorage)

    func snapshot() -> String {
        switch self {
        case .terminal(let terminal):
            return terminal.retainedBufferText()
        case .textStorage(let storage):
            return storage.string
        }
    }
}

struct ChannelOutputSearchMatch: Equatable {
    let range: NSRange
    let text: String
}

/// Search state shared by terminal-backed and text-backed channel surfaces.
///
/// The source is snapshotted on every refresh so terminal scrollback and newly
/// appended transcript output are reflected without retaining stale ranges.
@MainActor
final class ChannelOutputSearchModel {
    private let source: ChannelOutputSearchSource
    private(set) var query = ""
    private(set) var caseInsensitive = true
    private(set) var snapshot = ""
    private(set) var matches: [ChannelOutputSearchMatch] = []
    private(set) var currentIndex: Int?

    var currentMatch: ChannelOutputSearchMatch? {
        guard let currentIndex, matches.indices.contains(currentIndex) else {
            return nil
        }
        return matches[currentIndex]
    }

    init(source: ChannelOutputSearchSource) {
        self.source = source
    }

    func update(query: String, caseInsensitive: Bool) {
        self.query = query
        self.caseInsensitive = caseInsensitive
        refresh()
    }

    func refresh() {
        let previousMatch = currentMatch
        snapshot = source.snapshot()
        matches = Self.findMatches(
            query: query,
            in: snapshot,
            caseInsensitive: caseInsensitive
        )

        if let previousMatch,
           let preservedIndex = matches.firstIndex(of: previousMatch) {
            currentIndex = preservedIndex
        } else {
            currentIndex = matches.isEmpty ? nil : 0
        }
    }

    @discardableResult
    func next() -> ChannelOutputSearchMatch? {
        guard !matches.isEmpty else {
            currentIndex = nil
            return nil
        }
        currentIndex = ((currentIndex ?? -1) + 1) % matches.count
        return currentMatch
    }

    @discardableResult
    func previous() -> ChannelOutputSearchMatch? {
        guard !matches.isEmpty else {
            currentIndex = nil
            return nil
        }
        currentIndex = ((currentIndex ?? 0) - 1 + matches.count) % matches.count
        return currentMatch
    }

    private static func findMatches(
        query: String,
        in snapshot: String,
        caseInsensitive: Bool
    ) -> [ChannelOutputSearchMatch] {
        guard !query.isEmpty, !snapshot.isEmpty else { return [] }

        let haystack = snapshot as NSString
        let options: NSString.CompareOptions = caseInsensitive ? [.caseInsensitive] : []
        var remaining = NSRange(location: 0, length: haystack.length)
        var results: [ChannelOutputSearchMatch] = []

        while remaining.length > 0 {
            let found = haystack.range(of: query, options: options, range: remaining)
            guard found.location != NSNotFound else { break }
            results.append(
                ChannelOutputSearchMatch(
                    range: found,
                    text: haystack.substring(with: found)
                )
            )
            let nextLocation = NSMaxRange(found)
            remaining = NSRange(
                location: nextLocation,
                length: haystack.length - nextLocation
            )
        }

        return results
    }
}
