import AppKit
import SwiftTerm

@MainActor
enum ChannelOutputSearchSource {
    case terminal(HoloscapeTerminalView)
    case textStorage(NSTextStorage)
    case textView(NSTextView)

    func snapshot() -> String {
        switch self {
        case .terminal(let terminal):
            return terminal.retainedBufferText()
        case .textStorage(let storage):
            return storage.string
        case .textView(let textView):
            return textView.string
        }
    }

    func reveal(
        match: ChannelOutputSearchMatch?,
        query: String,
        caseInsensitive: Bool,
        direction: ChannelOutputSearchNavigation
    ) {
        switch self {
        case .terminal(let terminal):
            guard match != nil, !query.isEmpty else {
                terminal.clearSearch()
                return
            }
            let options = SearchOptions(caseSensitive: !caseInsensitive)
            switch direction {
            case .position(let index):
                terminal.clearSearch()
                for _ in 0...index {
                    _ = terminal.findNext(query, options: options)
                }
            case .next:
                _ = terminal.findNext(query, options: options)
            case .previous:
                _ = terminal.findPrevious(query, options: options)
            }
        case .textStorage:
            return
        case .textView(let textView):
            guard let match else {
                clearVisibleSearch()
                return
            }
            textView.setSelectedRange(match.range)
            textView.scrollRangeToVisible(match.range)
            textView.showFindIndicator(for: match.range)
        }
    }

    func clearVisibleSearch() {
        switch self {
        case .terminal(let terminal):
            terminal.clearSearch()
        case .textStorage:
            return
        case .textView(let textView):
            textView.setSelectedRange(NSRange(location: 0, length: 0))
        }
    }
}

enum ChannelOutputSearchNavigation {
    case position(Int)
    case next
    case previous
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

    func revealCurrentMatch() {
        source.reveal(
            match: currentMatch,
            query: query,
            caseInsensitive: caseInsensitive,
            direction: .position(currentIndex ?? 0)
        )
    }

    func clearVisibleSearch() {
        source.clearVisibleSearch()
    }

    @discardableResult
    func advanceAndReveal() -> ChannelOutputSearchMatch? {
        refresh()
        let match = next()
        source.reveal(
            match: match,
            query: query,
            caseInsensitive: caseInsensitive,
            direction: .next
        )
        return match
    }

    @discardableResult
    func retreatAndReveal() -> ChannelOutputSearchMatch? {
        refresh()
        let match = previous()
        source.reveal(
            match: match,
            query: query,
            caseInsensitive: caseInsensitive,
            direction: .previous
        )
        return match
    }

    func discardTransientState(clearVisibleSearch: Bool) {
        if clearVisibleSearch {
            source.clearVisibleSearch()
        }
        snapshot = ""
        matches = []
        currentIndex = nil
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
