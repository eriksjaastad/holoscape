import AppKit

private enum GroupChatTransportError: LocalizedError {
    case invalidEndpoint
    case nonHTTPResponse
    case httpStatus(Int)
    case malformedMessages

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            return "The chat endpoint is invalid"
        case .nonHTTPResponse:
            return "Server returned a non-HTTP response"
        case .httpStatus(let statusCode):
            return "Server returned HTTP \(statusCode)"
        case .malformedMessages:
            return "Server returned malformed messages"
        }
    }
}

private struct ChatTurnRole {
    let displayLabel: String
    let accentColor: NSColor
    let textColor: NSColor
    let backgroundColor: NSColor

    init(sender: String) {
        let normalized = sender.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "erik", "you", "user":
            displayLabel = "YOU"
            accentColor = NSColor(calibratedRed: 0.35, green: 0.82, blue: 1.0, alpha: 1.0)
            textColor = NSColor(calibratedWhite: 0.96, alpha: 1.0)
            backgroundColor = NSColor(calibratedRed: 0.05, green: 0.16, blue: 0.24, alpha: 1.0)
        case "system", "error":
            displayLabel = "SYSTEM"
            accentColor = NSColor(calibratedRed: 1.0, green: 0.62, blue: 0.30, alpha: 1.0)
            textColor = NSColor(calibratedWhite: 0.90, alpha: 1.0)
            backgroundColor = NSColor(calibratedRed: 0.18, green: 0.10, blue: 0.08, alpha: 1.0)
        default:
            displayLabel = normalized.isEmpty ? "AGENT" : normalized.uppercased()
            accentColor = NSColor(calibratedRed: 0.77, green: 0.45, blue: 1.0, alpha: 1.0)
            textColor = NSColor(calibratedWhite: 0.94, alpha: 1.0)
            backgroundColor = NSColor(calibratedRed: 0.12, green: 0.08, blue: 0.22, alpha: 1.0)
        }
    }
}

/// Loads group-chat endpoint URL and API key credentials from environment
/// variables and `~/.claude/agent-chat.env`.
enum GroupChatEnvironmentConfig {
    static var defaultEnvFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/agent-chat.env")
    }

    static func loadValidatedCredentials(
        from envFileURL: URL = defaultEnvFileURL
    ) -> (apiURL: URL, apiKey: String)? {
        let parsed = parseEnvFile(at: envFileURL)
        guard let apiURL = ExternalServiceURLValidator.url(from: parsed["AGENT_CHAT_URL"]),
              let apiKey = parsed["AGENT_CHAT_API_KEY"],
              !apiKey.isEmpty else {
            return nil
        }
        return (apiURL, apiKey)
    }

    static func loadAPIKey(
        envVarName: String?,
        fallbackEnvFileURL: URL = defaultEnvFileURL
    ) -> String {
        if let envName = envVarName, !envName.isEmpty,
           let value = ProcessInfo.processInfo.environment[envName], !value.isEmpty {
            return value
        }
        return parseEnvFile(at: fallbackEnvFileURL)["AGENT_CHAT_API_KEY"] ?? ""
    }

    private static func parseEnvFile(at url: URL) -> [String: String] {
        guard let content = try? String(contentsOf: url, encoding: .utf8) else {
            return [:]
        }
        var values: [String: String] = [:]
        for line in content.components(separatedBy: "\n") {
            guard let eqIndex = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eqIndex])
            if key == "AGENT_CHAT_URL" || key == "AGENT_CHAT_API_KEY" {
                values[key] = String(line[line.index(after: eqIndex)...])
            }
        }
        return values
    }
}

@MainActor
class GroupChatChannelController: NSObject, ChannelController {
    let channelId: UUID
    let channelType: ChannelType = .groupChat
    var hasUnread: Bool = false
    private(set) var state: ChannelState = .disconnected
    let commandHistory = CommandHistory()
    weak var delegate: ChannelControllerDelegate?

    private var appearanceConfig: AppearanceConfig?
    private var resolvedBodyFont: NSFont = TextChannelSkinApplier.defaultFont
    private var resolvedTextColor: NSColor = TextChannelSkinApplier.defaultTextColor
    private var customBodyTextColor: NSColor?

    var skinContext: SkinContext? {
        didSet { applyTextPresentation() }
    }

    func applySkinContext(_ skinContext: SkinContext?) {
        self.skinContext = skinContext
    }

    func applyAppearance(_ config: AppearanceConfig) {
        appearanceConfig = config
        applyTextPresentation()
    }

    /// Apply both skin context and appearance configuration in a single pass.
    func applyPresentation(skinContext: SkinContext?, appearance: AppearanceConfig) {
        appearanceConfig = appearance
        self.skinContext = skinContext
    }

    private func applyTextPresentation() {
        let applied = TextChannelSkinApplier.apply(
            to: textView,
            skinContext: skinContext,
            appearance: appearanceConfig
        )
        resolvedBodyFont = applied.font
        resolvedTextColor = applied.textColor
        customBodyTextColor = applied.hasCustomTextColor ? applied.textColor : nil
    }

    var backgroundColorForTesting: NSColor { textView.backgroundColor }
    var textColorForTesting: NSColor? { resolvedTextColor }
    var fontForTesting: NSFont? { resolvedBodyFont }
    var transcriptStringForTesting: String { textView.string }

    private static let messageGroupingWindow: TimeInterval = 5 * 60
    private var lastMessageSenderKey: String?
    private var lastMessageDate: Date?

    private let textView: NSTextView
    private let scrollView: NSScrollView
    let apiURL: String
    let apiKey: String
    let apiKeyEnv: String?
    private let sender: String = "erik"
    private var lastTimestamp: String?
    private var pollTimer: Timer?
    private var reconnectDelay: TimeInterval = 1.0
    private let maxReconnectDelay: TimeInterval = 30.0
    private let pollInterval: TimeInterval
    private var pollGeneration: UInt = 0
    private var isPollInFlight = false
    private let profileLabel: String
    private let session: URLSession
    let instanceNumber: Int?
    private(set) var customDisplayLabel: String?

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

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

    /// V2 initializer: constructed from SessionProfile fields.
    init(
        id: UUID,
        apiURL: String,
        apiKey: String,
        label: String,
        instanceNumber: Int?,
        apiKeyEnv: String? = nil,
        session: URLSession = .shared,
        pollInterval: TimeInterval = 3.0
    ) {
        self.channelId = id
        self.apiURL = apiURL.hasSuffix("/") ? String(apiURL.dropLast()) : apiURL
        self.apiKey = apiKey
        self.apiKeyEnv = apiKeyEnv
        self.profileLabel = label
        self.instanceNumber = instanceNumber
        self.session = session
        self.pollInterval = pollInterval

        let (scrollView, textView) = TextChannelSkinApplier.makeScrollableTextView()
        self.scrollView = scrollView
        self.textView = textView

        super.init()
    }

    /// V1 convenience initializer (backward compat).
    convenience init(id: UUID, apiURL: String, apiKey: String) {
        self.init(id: id, apiURL: apiURL, apiKey: apiKey, label: "Chat", instanceNumber: nil)
    }

    func sendInput(_ text: String) {
        submitInput(text) { _ in }
    }

    func submitInput(_ text: String, completion: @escaping @MainActor (Bool) -> Void) {
        guard state == .active, !text.isEmpty else {
            completion(false)
            return
        }
        let payload: [String: Any] = [
            "sender": sender,
            "body": text,
            "priority": "normal",
        ]

        guard let url = URL(string: "\(apiURL)/send") else {
            appendMessage("[Error] Failed to send: \(GroupChatTransportError.invalidEndpoint.localizedDescription)")
            completion(false)
            return
        }
        guard let jsonData = try? JSONSerialization.data(withJSONObject: payload) else {
            appendMessage("[Error] Failed to encode message.")
            completion(false)
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        request.httpBody = jsonData

        session.dataTask(with: request) { [weak self] _, response, error in
            Task { @MainActor [weak self] in
                guard let self else {
                    completion(false)
                    return
                }
                if let error {
                    self.appendMessage("[Error] Failed to send: \(error.localizedDescription)")
                    completion(false)
                    return
                }
                guard let httpResponse = response as? HTTPURLResponse else {
                    self.appendMessage("[Error] Failed to send: \(GroupChatTransportError.nonHTTPResponse.localizedDescription)")
                    completion(false)
                    return
                }
                guard (200..<300).contains(httpResponse.statusCode) else {
                    self.appendMessage("[Error] Failed to send: \(GroupChatTransportError.httpStatus(httpResponse.statusCode).localizedDescription)")
                    completion(false)
                    return
                }
                self.recordUserInteraction()
                self.commandHistory.add(text)
                completion(true)
            }
        }.resume()
    }

    func activate() {
        pollGeneration &+= 1
        isPollInFlight = false
        state = .connecting
        delegate?.channelStateDidChange(self, to: .connecting)
        reconnectDelay = 1.0
        activatedAt = nil
        startPolling()
    }

    func deactivate() {
        pollTimer?.invalidate()
        pollTimer = nil
        pollGeneration &+= 1
        isPollInFlight = false
        state = .disconnected
        activatedAt = nil
        delegate?.channelStateDidChange(self, to: .disconnected)
    }

    func retry() {
        activate()
    }

    func recordUserInteraction(at date: Date = Date()) {
        lastInteractionAt = date
    }

    func lastLines(_ count: Int) -> [String] {
        TextChannelSkinApplier.lastLines(count, from: textView)
    }

    // MARK: - Polling

    private func startPolling() {
        guard state != .disconnected else { return }
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.fetchMessages()
            }
        }
        fetchMessages()
    }

    private func fetchMessages() {
        guard !isPollInFlight else { return }
        var urlString = "\(apiURL)/messages?limit=50"
        if let since = lastTimestamp {
            let encoded = since.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? since
            urlString += "&since=\(encoded)"
        }

        guard let url = URL(string: urlString) else {
            handlePollingFailure(GroupChatTransportError.invalidEndpoint)
            return
        }

        var request = URLRequest(url: url)
        request.setValue(apiKey, forHTTPHeaderField: "X-API-Key")

        isPollInFlight = true
        let requestGeneration = pollGeneration
        session.dataTask(with: request) { [weak self] data, response, error in
            Task { @MainActor [weak self] in
                guard let self,
                      self.state != .disconnected,
                      requestGeneration == self.pollGeneration else { return }
                self.isPollInFlight = false

                if let error {
                    self.handlePollingFailure(error)
                    return
                }

                guard let httpResponse = response as? HTTPURLResponse else {
                    self.handlePollingFailure(GroupChatTransportError.nonHTTPResponse)
                    return
                }

                if httpResponse.statusCode == 401 || httpResponse.statusCode == 403 {
                    self.appendMessage("[Error] Authentication failed. Check API key.")
                    self.pollTimer?.invalidate()
                    self.state = .disconnected
                    self.delegate?.channelStateDidChange(self, to: .disconnected)
                    return
                }

                guard (200..<300).contains(httpResponse.statusCode) else {
                    self.handlePollingFailure(GroupChatTransportError.httpStatus(httpResponse.statusCode))
                    return
                }

                guard let data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let messages = json["messages"] as? [[String: Any]] else {
                    self.handlePollingFailure(GroupChatTransportError.malformedMessages)
                    return
                }

                if self.state != .active {
                    self.state = .active
                    let now = Date()
                    self.activatedAt = now
                    self.recordUserInteraction(at: now)
                    self.delegate?.channelStateDidChange(self, to: .active)
                    self.reconnectDelay = 1.0
                }

                // Auto-scroll only if at bottom; batch storage updates across the poll slice.
                let isAtBottom = self.isScrolledToBottom()
                var appendedAny = false
                self.textView.textStorage?.beginEditing()

                for msg in messages {
                    guard let msgSender = msg["sender"] as? String,
                          let body = msg["body"] as? String,
                          let ts = msg["ts"] as? String else { continue }

                    self.lastTimestamp = ts

                    let date = Self.isoFormatter.date(from: ts) ?? Date()
                    self.appendMessage(sender: msgSender, body: body, date: date, autoScroll: false)
                    appendedAny = true

                    if self.hasUnread == false {
                        self.hasUnread = true
                        self.delegate?.channelDidReceiveOutput(self)
                    }
                }
                self.textView.textStorage?.endEditing()
                if isAtBottom && appendedAny {
                    self.textView.scrollToEndOfDocument(nil)
                }
            }
        }.resume()
    }

    private func handlePollingFailure(_ error: Error) {
        guard state != .disconnected else { return }
        handleConnectionError(error)
    }

    private func handleConnectionError(_ error: Error) {
        appendMessage("[Error] Connection failed: \(error.localizedDescription). Reconnecting in \(Int(reconnectDelay))s...")
        state = .connecting
        delegate?.channelStateDidChange(self, to: .connecting)

        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: reconnectDelay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.startPolling()
            }
        }
        reconnectDelay = min(reconnectDelay * 2, maxReconnectDelay)
    }

    /// Normalize sender aliases (`erik`/`you`/`user` -> `"you"`) for message grouping.
    static func normalizedSenderKey(_ sender: String) -> String {
        let normalized = sender.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "erik", "you", "user":
            return "you"
        default:
            return normalized.isEmpty ? "agent" : normalized
        }
    }

    /// Returns true when a message from `sender` at `date` falls within the
    /// grouping window after `previousSenderKey` at `previousDate`.
    static func shouldGroupMessage(
        sender: String,
        date: Date,
        previousSenderKey: String?,
        previousDate: Date?
    ) -> Bool {
        guard let previousSenderKey, let previousDate else { return false }
        guard normalizedSenderKey(sender) == previousSenderKey else { return false }
        let elapsed = date.timeIntervalSince(previousDate)
        return elapsed >= 0 && elapsed <= messageGroupingWindow
    }

    enum ChatMessageSegment: Equatable {
        case text(String)
        case inlineCode(String)
        case codeBlock(language: String?, code: String)
    }

    private static let inlineCodeBackground = NSColor(srgbRed: 0.04, green: 0.06, blue: 0.10, alpha: 0.65)
    private static let inlineCodeForeground = NSColor(srgbRed: 0.78, green: 0.90, blue: 1.0, alpha: 1.0)
    private static let codeBlockBackground = NSColor(srgbRed: 0.03, green: 0.05, blue: 0.08, alpha: 0.85)
    private static let codeBlockForeground = NSColor(srgbRed: 0.84, green: 0.93, blue: 0.98, alpha: 1.0)

    /// Split a chat message body into plain text, inline code, and fenced code blocks.
    static func parseBodySegments(_ body: String) -> [ChatMessageSegment] {
        guard body.contains("`") else {
            return [.text(body)]
        }

        var segments: [ChatMessageSegment] = []
        var textStart = body.startIndex
        var cursor = body.startIndex

        while cursor < body.endIndex {
            if body[cursor...].hasPrefix("```") {
                let openEnd = body.index(cursor, offsetBy: 3)
                if let closeRange = body[openEnd...].range(of: "```") {
                    if textStart < cursor {
                        segments.append(contentsOf: parseInlineCodeSegments(in: String(body[textStart..<cursor])))
                    }
                    let rawBlock = String(body[openEnd..<closeRange.lowerBound])
                    let (language, code) = splitFencedBlock(rawBlock)
                    segments.append(.codeBlock(language: language, code: code))
                    var nextIndex = closeRange.upperBound
                    if nextIndex < body.endIndex, body[nextIndex] == "\n" {
                        nextIndex = body.index(after: nextIndex)
                    }
                    cursor = nextIndex
                    textStart = nextIndex
                    continue
                }
            }
            cursor = body.index(after: cursor)
        }

        if textStart < body.endIndex {
            segments.append(contentsOf: parseInlineCodeSegments(in: String(body[textStart..<body.endIndex])))
        }
        return segments
    }

    private static func splitFencedBlock(_ raw: String) -> (language: String?, code: String) {
        if let newlineIndex = raw.firstIndex(of: "\n") {
            let firstLine = String(raw[..<newlineIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            var code = String(raw[raw.index(after: newlineIndex)...])
            if code.hasSuffix("\n") {
                code.removeLast()
            }
            let language = (!firstLine.isEmpty && !firstLine.contains(" ")) ? firstLine : nil
            return (language, code)
        }
        return (nil, raw)
    }

    private static func parseInlineCodeSegments(in text: String) -> [ChatMessageSegment] {
        guard text.contains("`") else {
            return text.isEmpty ? [] : [.text(text)]
        }
        var result: [ChatMessageSegment] = []
        var textStart = text.startIndex
        var cursor = text.startIndex

        while cursor < text.endIndex {
            guard text[cursor] == "`" else {
                cursor = text.index(after: cursor)
                continue
            }
            let openRunEnd = backtickRunEnd(in: text, from: cursor)
            // Multi-backtick runs (empty `` or unclosed ```) stay literal text
            // instead of splitting into rogue single-backtick openers.
            guard text.distance(from: cursor, to: openRunEnd) == 1 else {
                cursor = openRunEnd
                continue
            }
            var search = openRunEnd
            var matchedClose: (start: String.Index, end: String.Index)?
            while search < text.endIndex, text[search] != "\n" {
                if text[search] == "`" {
                    let closeRunEnd = backtickRunEnd(in: text, from: search)
                    if text.distance(from: search, to: closeRunEnd) == 1 {
                        matchedClose = (search, closeRunEnd)
                        break
                    }
                    search = closeRunEnd
                    continue
                }
                search = text.index(after: search)
            }
            if let close = matchedClose, close.start > openRunEnd {
                if textStart < cursor {
                    result.append(.text(String(text[textStart..<cursor])))
                }
                result.append(.inlineCode(String(text[openRunEnd..<close.start])))
                cursor = close.end
                textStart = close.end
            } else {
                cursor = openRunEnd
            }
        }

        if textStart < text.endIndex {
            result.append(.text(String(text[textStart..<text.endIndex])))
        }
        return result
    }

    private static func backtickRunEnd(in text: String, from start: String.Index) -> String.Index {
        var index = start
        while index < text.endIndex, text[index] == "`" {
            index = text.index(after: index)
        }
        return index
    }

    static func attributedMessage(
        sender: String,
        body: String,
        date: Date,
        font bodyFontOverride: NSFont? = nil,
        includeHeader: Bool = true,
        bodyTextColorOverride: NSColor? = nil
    ) -> NSAttributedString {
        let role = ChatTurnRole(sender: sender)
        let timeString = TextChannelSkinApplier.formatTime(date)
        let fonts = TextChannelSkinApplier.DerivedChatFonts(baseBodyFont: bodyFontOverride)
        let bodyFont = fonts.body
        let headerFont = fonts.header
        let codeFont = fonts.code
        let bodyForeground = TextChannelSkinApplier.readableBodyForeground(
            preferred: bodyTextColorOverride,
            against: role.backgroundColor,
            fallback: role.textColor
        )
        let roleKey = TextChannelSkinApplier.transcriptRoleKey

        let message = NSMutableAttributedString()
        let bodyParagraph = NSMutableParagraphStyle()
        bodyParagraph.lineSpacing = 1.5
        bodyParagraph.headIndent = 16

        if includeHeader {
            let headerParagraph = NSMutableParagraphStyle()
            headerParagraph.paragraphSpacing = 2
            headerParagraph.paragraphSpacingBefore = 8
            headerParagraph.lineSpacing = 1.5
            headerParagraph.headIndent = 16
            headerParagraph.firstLineHeadIndent = 0

            bodyParagraph.paragraphSpacing = 4
            bodyParagraph.firstLineHeadIndent = 0

            let label = "▌ \(role.displayLabel)  \(timeString)\n"
            message.append(NSAttributedString(
                string: label,
                attributes: [
                    .font: headerFont,
                    .foregroundColor: role.accentColor,
                    .backgroundColor: role.backgroundColor,
                    .paragraphStyle: headerParagraph,
                    roleKey: TextChannelSkinApplier.TranscriptRunRole.header.rawValue,
                ]
            ))
            message.append(NSAttributedString(
                string: "  ",
                attributes: [
                    .font: bodyFont,
                    .foregroundColor: bodyForeground,
                    .backgroundColor: role.backgroundColor,
                    .paragraphStyle: bodyParagraph,
                    roleKey: TextChannelSkinApplier.TranscriptRunRole.body.rawValue,
                ]
            ))
        } else {
            bodyParagraph.paragraphSpacing = 3
            bodyParagraph.firstLineHeadIndent = 4

            message.append(NSAttributedString(
                string: "\(timeString)  ",
                attributes: [
                    .font: headerFont,
                    .foregroundColor: role.accentColor.withAlphaComponent(0.65),
                    .backgroundColor: role.backgroundColor,
                    .paragraphStyle: bodyParagraph,
                    roleKey: TextChannelSkinApplier.TranscriptRunRole.header.rawValue,
                ]
            ))
        }

        let codeBlockParagraph = NSMutableParagraphStyle()
        codeBlockParagraph.paragraphSpacing = 4
        codeBlockParagraph.paragraphSpacingBefore = 2
        codeBlockParagraph.lineSpacing = 1.5
        codeBlockParagraph.headIndent = 20
        codeBlockParagraph.firstLineHeadIndent = 20

        let segments = parseBodySegments(body)
        for segment in segments {
            switch segment {
            case .text(let chunk):
                message.append(NSAttributedString(
                    string: chunk,
                    attributes: [
                        .font: bodyFont,
                        .foregroundColor: bodyForeground,
                        .backgroundColor: role.backgroundColor,
                        .paragraphStyle: bodyParagraph,
                        roleKey: TextChannelSkinApplier.TranscriptRunRole.body.rawValue,
                    ]
                ))
            case .inlineCode(let code):
                message.append(NSAttributedString(
                    string: code,
                    attributes: [
                        .font: codeFont,
                        .foregroundColor: inlineCodeForeground,
                        .backgroundColor: inlineCodeBackground,
                        .paragraphStyle: bodyParagraph,
                        roleKey: TextChannelSkinApplier.TranscriptRunRole.inlineCode.rawValue,
                    ]
                ))
            case .codeBlock(let language, let code):
                if !message.mutableString.hasSuffix("\n") {
                    message.append(NSAttributedString(
                        string: "\n",
                        attributes: [
                            .font: bodyFont,
                            .foregroundColor: bodyForeground,
                            .backgroundColor: role.backgroundColor,
                            .paragraphStyle: bodyParagraph,
                            roleKey: TextChannelSkinApplier.TranscriptRunRole.body.rawValue,
                        ]
                    ))
                }
                if let language, !language.isEmpty {
                    message.append(NSAttributedString(
                        string: "  \(language)\n",
                        attributes: [
                            .font: headerFont,
                            .foregroundColor: inlineCodeForeground.withAlphaComponent(0.70),
                            .backgroundColor: codeBlockBackground,
                            .paragraphStyle: codeBlockParagraph,
                            roleKey: TextChannelSkinApplier.TranscriptRunRole.codeLanguage.rawValue,
                        ]
                    ))
                }
                message.append(NSAttributedString(
                    string: "  \(code.replacingOccurrences(of: "\n", with: "\n  "))\n",
                    attributes: [
                        .font: codeFont,
                        .foregroundColor: codeBlockForeground,
                        .backgroundColor: codeBlockBackground,
                        .paragraphStyle: codeBlockParagraph,
                        roleKey: TextChannelSkinApplier.TranscriptRunRole.codeBlock.rawValue,
                    ]
                ))
            }
        }

        if !message.mutableString.hasSuffix("\n") {
            let lastAttributes: [NSAttributedString.Key: Any] = [
                .font: bodyFont,
                .foregroundColor: bodyForeground,
                .backgroundColor: role.backgroundColor,
                .paragraphStyle: bodyParagraph,
                roleKey: TextChannelSkinApplier.TranscriptRunRole.body.rawValue,
            ]
            message.append(NSAttributedString(string: "\n", attributes: lastAttributes))
        }
        return message
    }

    private func appendMessage(sender: String, body: String, date: Date = Date(), autoScroll: Bool = true) {
        let includeHeader = !Self.shouldGroupMessage(
            sender: sender,
            date: date,
            previousSenderKey: lastMessageSenderKey,
            previousDate: lastMessageDate
        )
        lastMessageSenderKey = Self.normalizedSenderKey(sender)
        lastMessageDate = date
        let attributed = NSMutableAttributedString(attributedString: Self.attributedMessage(
            sender: sender,
            body: body,
            date: date,
            font: resolvedBodyFont,
            includeHeader: includeHeader,
            bodyTextColorOverride: customBodyTextColor
        ))
        TextChannelSkinApplier.applyBackgroundAlpha(textView.backgroundColor.alphaComponent, to: attributed)
        textView.textStorage?.append(attributed)
        if autoScroll {
            textView.scrollToEndOfDocument(nil)
        }
    }

    private func appendMessage(_ text: String, autoScroll: Bool = true) {
        appendMessage(sender: "system", body: text, autoScroll: autoScroll)
    }

    private func isScrolledToBottom() -> Bool {
        let clipView = scrollView.contentView
        let documentHeight = textView.frame.height
        let clipHeight = clipView.bounds.height
        let scrollPosition = clipView.bounds.origin.y
        return scrollPosition + clipHeight >= documentHeight - 20
    }
}
