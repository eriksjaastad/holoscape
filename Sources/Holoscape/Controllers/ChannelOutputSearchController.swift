import AppKit

/// Routes keyboard search commands and keeps one search model per channel.
///
/// Query and match position belong to the channel, not the window, so switching
/// channels while the bar is open cannot leak one channel's search state into another.
@MainActor
final class ChannelOutputSearchController {
    enum KeyAction: Equatable {
        case open
        case next
        case previous
        case close
        case ignored
    }

    private(set) var isPresented = false
    private(set) var activeChannelID: UUID?
    private var models: [UUID: ChannelOutputSearchModel] = [:]

    var activeModel: ChannelOutputSearchModel? {
        guard let activeChannelID else { return nil }
        return models[activeChannelID]
    }

    var activeQuery: String {
        activeModel?.query ?? ""
    }

    func register(channelID: UUID, source: ChannelOutputSearchSource) {
        if models[channelID] == nil {
            models[channelID] = ChannelOutputSearchModel(source: source)
        }
    }

    func remove(channelID: UUID) {
        models.removeValue(forKey: channelID)
        if activeChannelID == channelID {
            activeChannelID = nil
        }
    }

    func activate(channelID: UUID) {
        if activeChannelID != channelID {
            activeModel?.clearVisibleSearch()
        }
        activeChannelID = channelID
        if isPresented, !activeQuery.isEmpty {
            activeModel?.refresh()
            activeModel?.revealCurrentMatch()
        }
    }

    func present() {
        isPresented = true
        if !activeQuery.isEmpty {
            activeModel?.refresh()
            activeModel?.revealCurrentMatch()
        }
    }

    func close() {
        isPresented = false
        for model in models.values {
            model.discardTransientState(clearVisibleSearch: true)
        }
    }

    @discardableResult
    func updateQuery(_ query: String) -> ChannelOutputSearchModel? {
        activeModel?.update(query: query, caseInsensitive: true)
        activeModel?.revealCurrentMatch()
        return activeModel
    }

    @discardableResult
    func next() -> ChannelOutputSearchMatch? {
        activeModel?.advanceAndReveal()
    }

    @discardableResult
    func previous() -> ChannelOutputSearchMatch? {
        activeModel?.retreatAndReveal()
    }

    /// Handles the search shortcut family without depending on an AppKit window.
    /// The caller decides how to present or close the actual bar.
    @discardableResult
    func handleKey(
        key: String,
        modifiers: NSEvent.ModifierFlags = []
    ) -> KeyAction {
        let normalizedKey = key.lowercased()
        let command = modifiers.contains(.command)
        let shift = modifiers.contains(.shift)

        if command && normalizedKey == "f" {
            isPresented = true
            return .open
        }
        guard isPresented else { return .ignored }

        if normalizedKey == "escape" {
            isPresented = false
            return .close
        }
        if normalizedKey == "return" || normalizedKey == "enter" {
            return .next
        }
        if command && normalizedKey == "g" {
            return shift ? .previous : .next
        }
        return .ignored
    }
}
