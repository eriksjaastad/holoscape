import Foundation

indirect enum SplitLayoutNode: Codable, Equatable, Sendable {
    case pane(PaneConfig)
    case split(isVertical: Bool, children: [SplitLayoutNode])
}

struct SplitLayoutConfig: Codable, Equatable, Sendable {
    var panes: [PaneConfig]
    var activePaneId: UUID?
    var rootNode: SplitLayoutNode? = nil

    static let `default` = SplitLayoutConfig(panes: [], activePaneId: nil, rootNode: nil)
}

struct PaneConfig: Codable, Equatable, Sendable {
    let paneId: UUID
    let channelId: UUID
}
