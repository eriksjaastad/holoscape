import AppKit

@MainActor
class MCPChannelController: NSObject, ChannelController {
    let channelId: UUID
    let channelType: ChannelType = .mcp
    var hasUnread: Bool = false
    private(set) var state: ChannelState = .disconnected
    let commandHistory = CommandHistory()
    weak var delegate: ChannelControllerDelegate?

    private let textView: NSTextView
    private let scrollView: NSScrollView
    private let mcpClient: MCPClient
    let profileLabel: String
    let instanceNumber: Int?
    private(set) var customDisplayLabel: String?

    private var appearanceConfig: AppearanceConfig?

    var skinContext: SkinContext? {
        didSet { TextChannelSkinApplier.apply(to: textView, skinContext: skinContext, appearance: appearanceConfig) }
    }

    func applySkinContext(_ skinContext: SkinContext?) {
        self.skinContext = skinContext
    }

    func applyAppearance(_ config: AppearanceConfig) {
        appearanceConfig = config
        TextChannelSkinApplier.apply(to: textView, skinContext: skinContext, appearance: config)
    }

    /// Apply both skin context and appearance configuration in a single pass.
    func applyPresentation(skinContext: SkinContext?, appearance: AppearanceConfig) {
        appearanceConfig = appearance
        self.skinContext = skinContext
    }

    var backgroundColorForTesting: NSColor { textView.backgroundColor }
    var textColorForTesting: NSColor? { textView.textColor }
    var fontForTesting: NSFont? { textView.font }

    private(set) var activatedAt: Date?
    private(set) var lastInteractionAt: Date = Date()

    var displayLabel: String {
        if let customDisplayLabel {
            return customDisplayLabel
        }
        if let num = instanceNumber {
            return "\(profileLabel) \(num)"
        }
        return profileLabel
    }

    func setCustomDisplayLabel(_ label: String?) {
        customDisplayLabel = ChannelCustomDisplayLabel.normalized(label)
    }

    var contentView: NSView { scrollView }

    /// The endpoint URL (for persistence).
    let endpoint: URL

    init(id: UUID, endpoint: URL, label: String, instanceNumber: Int?) {
        self.channelId = id
        self.endpoint = endpoint
        self.mcpClient = MCPClient(endpoint: endpoint)
        self.profileLabel = label
        self.instanceNumber = instanceNumber

        let (scrollView, textView) = TextChannelSkinApplier.makeScrollableTextView()
        self.scrollView = scrollView
        self.textView = textView

        super.init()
    }

    func activate() {
        state = .connecting
        delegate?.channelStateDidChange(self, to: .connecting)

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.mcpClient.initialize()
                self.state = .active
                let now = Date()
                self.activatedAt = now
                self.recordUserInteraction(at: now)
                self.delegate?.channelStateDidChange(self, to: .active)
                self.appendMessage("[System] Connected to MCP endpoint.")
            } catch {
                self.state = .disconnected
                self.delegate?.channelStateDidChange(self, to: .disconnected)
                self.appendMessage("[Error] Connection failed: \(error.localizedDescription)")
            }
        }
    }

    func sendInput(_ text: String) {
        submitInput(text) { _ in }
    }

    func submitInput(_ text: String, completion: @escaping @MainActor (Bool) -> Void) {
        guard !text.isEmpty, state == .active else {
            completion(false)
            return
        }
        Task { [weak self] in
            guard let self else {
                completion(false)
                return
            }
            do {
                let response = try await self.mcpClient.sendMessage(text)
                self.recordUserInteraction()
                self.commandHistory.add(text)
                let timeString = TextChannelSkinApplier.formatTime(Date())
                self.appendMessage("[\(timeString)] you: \(text)")
                let responseTime = TextChannelSkinApplier.formatTime(Date())
                self.appendMessage("[\(responseTime)] CEO: \(response)")
                self.delegate?.channelDidReceiveOutput(self)
                completion(true)
            } catch {
                self.appendMessage("[Error] Failed to send: \(error.localizedDescription)")
                completion(false)
            }
        }
    }

    func deactivate() {
        state = .disconnected
        activatedAt = nil
        delegate?.channelStateDidChange(self, to: .disconnected)
    }

    func retry() { activate() }

    func recordUserInteraction(at date: Date = Date()) {
        lastInteractionAt = date
    }

    func lastLines(_ count: Int) -> [String] {
        TextChannelSkinApplier.lastLines(count, from: textView)
    }

    private func appendMessage(_ text: String) {
        TextChannelSkinApplier.appendPlainLine(text, to: textView)
    }
}
