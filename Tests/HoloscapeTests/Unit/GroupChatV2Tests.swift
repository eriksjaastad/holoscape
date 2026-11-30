import AppKit
import XCTest
@testable import Holoscape

final class GroupChatV2Tests: XCTestCase {

    override func tearDown() {
        GroupChatURLProtocolStub.removeHandler()
        super.tearDown()
    }

    @MainActor
    func testSubmitInputRejectsDisconnectedChannelWithoutSending() async {
        let sendRequest = expectation(description: "send request")
        sendRequest.isInverted = true
        let session = makeStubbedSession()
        defer { session.invalidateAndCancel() }
        GroupChatURLProtocolStub.setHandler { request in
            if request.url?.path == "/send" {
                sendRequest.fulfill()
            }
            return Self.httpResponse(for: request, statusCode: 204, body: "")
        }
        let controller = GroupChatChannelController(
            id: UUID(),
            apiURL: "https://chat.example.com",
            apiKey: "key",
            label: "Chat",
            instanceNumber: nil,
            session: session
        )

        var accepted: Bool?
        controller.submitInput("should wait") { accepted = $0 }

        XCTAssertEqual(accepted, false)
        await fulfillment(of: [sendRequest], timeout: 0.1)
        XCTAssertEqual(controller.commandHistory.count, 0)
    }

    @MainActor
    func testSendInputSurfacesNonSuccessHTTPResponse() async throws {
        let requestReceived = expectation(description: "send request received")
        let pollReceived = expectation(description: "poll request received")
        let session = makeStubbedSession()
        defer { session.invalidateAndCancel() }
        GroupChatURLProtocolStub.setHandler { request in
            switch request.url?.path {
            case "/messages":
                pollReceived.fulfill()
                return Self.httpResponse(for: request, statusCode: 200, body: #"{"messages":[]}"#)
            case "/send":
                XCTAssertEqual(request.httpMethod, "POST")
                requestReceived.fulfill()
                return Self.httpResponse(for: request, statusCode: 503, body: #"{"error":"unavailable"}"#)
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return Self.httpResponse(for: request, statusCode: 404, body: "")
            }
        }
        let controller = GroupChatChannelController(
            id: UUID(),
            apiURL: "https://chat.example.com",
            apiKey: "key",
            label: "Chat",
            instanceNumber: nil,
            session: session
        )
        defer { controller.deactivate() }

        controller.activate()
        await fulfillment(of: [pollReceived], timeout: 1)
        try await waitUntilActive(controller)
        controller.sendInput("hello")

        await fulfillment(of: [requestReceived], timeout: 1)
        try await waitForLine(containing: "Failed to send: Server returned HTTP 503", in: controller)
    }

    @MainActor
    func testPollingRejectsNonHTTPResponseWithoutMarkingChannelActive() async throws {
        let requestReceived = expectation(description: "poll request received")
        let session = makeStubbedSession()
        defer { session.invalidateAndCancel() }
        GroupChatURLProtocolStub.setHandler { request in
            requestReceived.fulfill()
            let response = URLResponse(
                url: try XCTUnwrap(request.url),
                mimeType: "application/json",
                expectedContentLength: 2,
                textEncodingName: "utf-8"
            )
            return GroupChatURLProtocolStub.StubResponse(response: response, data: Data("{}".utf8))
        }
        let controller = GroupChatChannelController(
            id: UUID(),
            apiURL: "https://chat.example.com",
            apiKey: "key",
            label: "Chat",
            instanceNumber: nil,
            session: session
        )
        defer { controller.deactivate() }

        controller.activate()

        await fulfillment(of: [requestReceived], timeout: 1)
        try await waitForLine(containing: "Connection failed: Server returned a non-HTTP response", in: controller)
        XCTAssertEqual(controller.state, .connecting)
        XCTAssertNil(controller.activatedAt)
    }

    @MainActor
    func testPollingRejectsMalformedSuccessBodyWithoutMarkingChannelActive() async throws {
        let requestReceived = expectation(description: "poll request received")
        let session = makeStubbedSession()
        defer { session.invalidateAndCancel() }
        GroupChatURLProtocolStub.setHandler { request in
            requestReceived.fulfill()
            return Self.httpResponse(for: request, statusCode: 200, body: "not-json")
        }
        let controller = GroupChatChannelController(
            id: UUID(),
            apiURL: "https://chat.example.com",
            apiKey: "key",
            label: "Chat",
            instanceNumber: nil,
            session: session
        )
        defer { controller.deactivate() }

        controller.activate()

        await fulfillment(of: [requestReceived], timeout: 1)
        try await waitForLine(containing: "Connection failed: Server returned malformed messages", in: controller)
        XCTAssertEqual(controller.state, .connecting)
        XCTAssertNil(controller.activatedAt)
    }

    @MainActor
    func testPollingRejectsNonSuccessHTTPResponseWithoutMarkingChannelActive() async throws {
        let requestReceived = expectation(description: "poll request received")
        let session = makeStubbedSession()
        defer { session.invalidateAndCancel() }
        GroupChatURLProtocolStub.setHandler { request in
            requestReceived.fulfill()
            return Self.httpResponse(for: request, statusCode: 503, body: #"{"messages":[]}"#)
        }
        let controller = GroupChatChannelController(
            id: UUID(),
            apiURL: "https://chat.example.com",
            apiKey: "key",
            label: "Chat",
            instanceNumber: nil,
            session: session
        )
        defer { controller.deactivate() }

        controller.activate()

        await fulfillment(of: [requestReceived], timeout: 1)
        try await waitForLine(containing: "Connection failed: Server returned HTTP 503", in: controller)
        XCTAssertEqual(controller.state, .connecting)
        XCTAssertNil(controller.activatedAt)
    }

    @MainActor
    func testPollingPreservesAuthenticationFailureHandling() async throws {
        let requestReceived = expectation(description: "poll request received")
        let session = makeStubbedSession()
        defer { session.invalidateAndCancel() }
        GroupChatURLProtocolStub.setHandler { request in
            requestReceived.fulfill()
            return Self.httpResponse(for: request, statusCode: 401, body: #"{"error":"unauthorized"}"#)
        }
        let controller = GroupChatChannelController(
            id: UUID(),
            apiURL: "https://chat.example.com",
            apiKey: "bad-key",
            label: "Chat",
            instanceNumber: nil,
            session: session
        )
        defer { controller.deactivate() }

        controller.activate()

        await fulfillment(of: [requestReceived], timeout: 1)
        try await waitForLine(containing: "Authentication failed. Check API key.", in: controller)
        XCTAssertEqual(controller.state, .disconnected)
        XCTAssertNil(controller.activatedAt)
    }

    @MainActor
    func testDeactivateCancelsInvalidEndpointReconnectTimer() async throws {
        let controller = GroupChatChannelController(
            id: UUID(),
            apiURL: "http://[",
            apiKey: "key",
            label: "Chat",
            instanceNumber: nil
        )

        controller.activate()
        controller.deactivate()
        try await Task.sleep(for: .milliseconds(1_200))

        XCTAssertEqual(controller.state, .disconnected)
    }

    @MainActor
    func testLateInvalidPollingResponseDoesNotReactivateDeactivatedChannel() async throws {
        let requestReceived = expectation(description: "poll request received")
        let session = makeStubbedSession()
        defer { session.invalidateAndCancel() }
        GroupChatURLProtocolStub.setHandler { request in
            requestReceived.fulfill()
            let response = URLResponse(
                url: try XCTUnwrap(request.url),
                mimeType: "application/json",
                expectedContentLength: 2,
                textEncodingName: "utf-8"
            )
            return GroupChatURLProtocolStub.StubResponse(
                response: response,
                data: Data("{}".utf8),
                delay: 0.1
            )
        }
        let controller = GroupChatChannelController(
            id: UUID(),
            apiURL: "https://chat.example.com",
            apiKey: "key",
            label: "Chat",
            instanceNumber: nil,
            session: session
        )

        controller.activate()
        await fulfillment(of: [requestReceived], timeout: 1)
        controller.deactivate()
        try await Task.sleep(for: .milliseconds(200))

        XCTAssertEqual(controller.state, .disconnected)
        XCTAssertFalse(controller.lastLines(20).contains { $0.contains("Connection failed") })
    }

    @MainActor
    func testPollingSerializesRequestsWhenResponseLatencyExceedsInterval() async throws {
        let firstRequestStarted = expectation(description: "first poll started")
        let requestCount = LockedCounter()
        let session = makeStubbedSession()
        defer { session.invalidateAndCancel() }
        GroupChatURLProtocolStub.setHandler { request in
            if requestCount.increment() == 1 {
                firstRequestStarted.fulfill()
            }
            return Self.httpResponse(
                for: request,
                statusCode: 200,
                body: #"{"messages":[{"sender":"claude","body":"slow success","ts":"2026-09-30T23:00:00.000Z"}]}"#,
                delay: 0.2
            )
        }
        let controller = GroupChatChannelController(
            id: UUID(),
            apiURL: "https://chat.example.com",
            apiKey: "key",
            label: "Chat",
            instanceNumber: nil,
            session: session,
            pollInterval: 0.05
        )
        defer { controller.deactivate() }

        controller.activate()
        await fulfillment(of: [firstRequestStarted], timeout: 1)
        try await Task.sleep(for: .milliseconds(125))

        XCTAssertEqual(requestCount.current, 1)
        try await waitForLine(containing: "slow success", in: controller)
        XCTAssertEqual(controller.state, .active)
    }

    @MainActor
    func testSuccessfulSendAndPollingPreserveCurrentBehavior() async throws {
        let sendReceived = expectation(description: "send request received")
        let pollReceived = expectation(description: "poll request received")
        let session = makeStubbedSession()
        defer { session.invalidateAndCancel() }
        GroupChatURLProtocolStub.setHandler { request in
            switch request.url?.path {
            case "/send":
                sendReceived.fulfill()
                return Self.httpResponse(for: request, statusCode: 204, body: "")
            case "/messages":
                pollReceived.fulfill()
                return Self.httpResponse(
                    for: request,
                    statusCode: 200,
                    body: #"{"messages":[{"sender":"claude","body":"ready","ts":"2026-09-30T23:00:00.000Z"}]}"#
                )
            default:
                XCTFail("Unexpected request: \(request.url?.absoluteString ?? "nil")")
                return Self.httpResponse(for: request, statusCode: 404, body: "")
            }
        }
        let controller = GroupChatChannelController(
            id: UUID(),
            apiURL: "https://chat.example.com",
            apiKey: "key",
            label: "Chat",
            instanceNumber: nil,
            session: session
        )
        defer { controller.deactivate() }

        controller.activate()
        await fulfillment(of: [pollReceived], timeout: 1)
        try await waitForLine(containing: "ready", in: controller)
        XCTAssertEqual(controller.state, .active)
        controller.sendInput("hello")
        await fulfillment(of: [sendReceived], timeout: 1)
        XCTAssertNotNil(controller.activatedAt)
        XCTAssertFalse(controller.lastLines(20).contains { $0.contains("[Error]") })
    }

    private func makeStubbedSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GroupChatURLProtocolStub.self]
        return URLSession(configuration: configuration)
    }

    private static func httpResponse(
        for request: URLRequest,
        statusCode: Int,
        body: String,
        delay: TimeInterval = 0
    ) -> GroupChatURLProtocolStub.StubResponse {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        return GroupChatURLProtocolStub.StubResponse(
            response: response,
            data: Data(body.utf8),
            delay: delay
        )
    }

    @MainActor
    private func waitForLine(
        containing expected: String,
        in controller: GroupChatChannelController
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(1)
        while ContinuousClock.now < deadline {
            if controller.lastLines(20).contains(where: { $0.contains(expected) }) {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for line containing: \(expected). Lines: \(controller.lastLines(20))")
    }

    @MainActor
    private func waitUntilActive(_ controller: GroupChatChannelController) async throws {
        let deadline = ContinuousClock.now + .seconds(1)
        while ContinuousClock.now < deadline {
            if controller.state == .active {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for group chat to become active; state: \(controller.state)")
    }

    @MainActor
    func testV2DisplayLabelWithLabel() {
        let controller = GroupChatChannelController(id: UUID(), apiURL: "https://chat.example.com", apiKey: "key", label: "Group Chat", instanceNumber: nil)
        XCTAssertEqual(controller.displayLabel, "Group Chat")
    }

    @MainActor
    func testV2DisplayLabelWithInstance() {
        let controller = GroupChatChannelController(id: UUID(), apiURL: "https://chat.example.com", apiKey: "key", label: "Group Chat", instanceNumber: 2)
        XCTAssertEqual(controller.displayLabel, "Group Chat 2")
    }

    @MainActor
    func testBuiltInGroupChatCreationPreservesAssignedInstanceNumber() {
        let controller = MainWindowController.builtInGroupChatController(
            id: UUID(),
            apiURL: URL(string: "https://chat.example.com")!,
            apiKey: "key",
            label: "Chat",
            instanceNumber: 2
        )

        XCTAssertEqual(controller.instanceNumber, 2)
        XCTAssertEqual(controller.displayLabel, "Chat 2")
    }

    @MainActor
    func testNumberedGroupChatCustomLabelIsExactPresentationValue() {
        let controller = GroupChatChannelController(id: UUID(), apiURL: "https://chat.example.com", apiKey: "key", label: "Group Chat", instanceNumber: 2)

        controller.setCustomDisplayLabel("Build")

        XCTAssertEqual(controller.displayLabel, "Build")
    }

    @MainActor
    func testV1ConvenienceInitDisplaysChat() {
        let controller = GroupChatChannelController(id: UUID(), apiURL: "https://chat.example.com", apiKey: "key")
        XCTAssertEqual(controller.displayLabel, "Chat")
    }

    @MainActor
    func testActivatedAtInitiallyNil() {
        let controller = GroupChatChannelController(id: UUID(), apiURL: "https://chat.example.com", apiKey: "key", label: "Chat", instanceNumber: nil)
        XCTAssertNil(controller.activatedAt)
    }

    @MainActor
    func testDeactivateResetsActivatedAt() {
        let controller = GroupChatChannelController(id: UUID(), apiURL: "https://chat.example.com", apiKey: "key", label: "Chat", instanceNumber: nil)
        controller.deactivate()
        XCTAssertNil(controller.activatedAt)
        XCTAssertEqual(controller.state, .disconnected)
    }

    @MainActor
    func testApiURLAndKeyAccessible() {
        let controller = GroupChatChannelController(id: UUID(), apiURL: "https://chat.example.com/", apiKey: "my-key", label: "Chat", instanceNumber: nil, apiKeyEnv: "MY_KEY_ENV")
        XCTAssertEqual(controller.apiURL, "https://chat.example.com")  // trailing slash stripped
        XCTAssertEqual(controller.apiKey, "my-key")
        XCTAssertEqual(controller.apiKeyEnv, "MY_KEY_ENV")
    }

    @MainActor
    func testMessageStylingDistinguishesUserFromAgentTurns() {
        let date = Date(timeIntervalSince1970: 0)
        let user = GroupChatChannelController.attributedMessage(sender: "erik", body: "Open the log", date: date)
        let agent = GroupChatChannelController.attributedMessage(sender: "claude", body: "Reading it now", date: date)

        XCTAssertTrue(user.string.contains("YOU"))
        XCTAssertTrue(agent.string.contains("CLAUDE"))

        let userAccent = user.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        let agentAccent = agent.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        XCTAssertNotEqual(userAccent, agentAccent)

        let userBackground = user.attribute(.backgroundColor, at: 0, effectiveRange: nil) as? NSColor
        let agentBackground = agent.attribute(.backgroundColor, at: 0, effectiveRange: nil) as? NSColor
        XCTAssertNotEqual(userBackground, agentBackground)
    }

    @MainActor
    func testTextChannelControllersApplyAppearanceConfig() {
        let groupChat = GroupChatChannelController(id: UUID(), apiURL: "https://chat.example.com", apiKey: "key", label: "Chat", instanceNumber: nil)
        let mcp = MCPChannelController(id: UUID(), endpoint: URL(string: "https://mcp.example.com")!, label: "MCP", instanceNumber: nil)
        let bridge = BridgeChannelController(id: UUID(), channelManager: ChannelManager(configService: ConfigService()), instanceNumber: nil)

        let config = AppearanceConfig(
            backgroundColor: "#16202a",
            transparency: 1.0,
            fontFamily: "Menlo",
            fontSize: 16,
            ansiColors: ["foreground": "#d8e4f0"],
            themeName: nil,
            themeOverrides: nil,
            skinName: nil,
            customShaderPath: nil
        )

        groupChat.applyAppearance(config)
        mcp.applyAppearance(config)
        bridge.applyAppearance(config)

        let expectedBg = NSColor(hex: "#16202a")
        let expectedFg = NSColor(hex: "#d8e4f0")
        XCTAssertEqual(groupChat.backgroundColorForTesting, expectedBg)
        XCTAssertEqual(groupChat.textColorForTesting, expectedFg)
        XCTAssertEqual(groupChat.fontForTesting?.pointSize, 16)
        XCTAssertEqual(mcp.backgroundColorForTesting, expectedBg)
        XCTAssertEqual(bridge.backgroundColorForTesting, expectedBg)

        let rendered = GroupChatChannelController.attributedMessage(
            sender: "agent",
            body: "hello",
            date: Date(),
            font: groupChat.fontForTesting
        )
        let bodyAttrs = rendered.attributes(at: rendered.length - 2, effectiveRange: nil)
        XCTAssertEqual((bodyAttrs[.font] as? NSFont)?.pointSize, 16)
    }

    @MainActor
    func testPollingRetainsConfiguredBodyFontAcrossMessagesAndPreservesRoleStylesOnPresentationUpdate() async throws {
        let pollReceived = expectation(description: "poll received")
        let session = makeStubbedSession()
        defer { session.invalidateAndCancel() }

        let payload = """
        {"messages":[
            {"sender":"claude","body":"first","ts":"2026-09-30T23:00:00.000Z"},
            {"sender":"erik","body":"second `code()`","ts":"2026-09-30T23:00:05.000Z"}
        ]}
        """
        GroupChatURLProtocolStub.setHandler { request in
            if request.url?.path == "/messages" {
                pollReceived.fulfill()
                return Self.httpResponse(for: request, statusCode: 200, body: payload)
            }
            return Self.httpResponse(for: request, statusCode: 404, body: "")
        }

        let controller = GroupChatChannelController(
            id: UUID(),
            apiURL: "https://chat.example.com",
            apiKey: "key",
            label: "Chat",
            instanceNumber: nil,
            session: session
        )
        defer { controller.deactivate() }

        let config16 = AppearanceConfig(
            backgroundColor: "#16202a",
            transparency: 1.0,
            fontFamily: "Menlo",
            fontSize: 16,
            ansiColors: ["foreground": "#d8e4f0"],
            themeName: nil,
            themeOverrides: nil,
            skinName: nil,
            customShaderPath: nil
        )
        controller.applyAppearance(config16)
        controller.activate()
        await fulfillment(of: [pollReceived], timeout: 1)
        try await waitForLine(containing: "code()", in: controller)

        let scrollView = try XCTUnwrap(controller.contentView as? NSScrollView)
        let textView = try XCTUnwrap(scrollView.documentView as? NSTextView)
        let storage = try XCTUnwrap(textView.textStorage)
        let transcript = storage.string as NSString

        let header2Loc = transcript.range(of: "▌ YOU").location
        let body2Loc = transcript.range(of: "second ").location
        let codeLoc = transcript.range(of: "code()").location
        XCTAssertNotEqual(header2Loc, NSNotFound)
        XCTAssertNotEqual(body2Loc, NSNotFound)
        XCTAssertNotEqual(codeLoc, NSNotFound)

        // Finding #1: 2nd message retains configured 16pt body font instead of reading char-0 header font.
        XCTAssertEqual((storage.attribute(.font, at: header2Loc, effectiveRange: nil) as? NSFont)?.pointSize, 14)
        XCTAssertEqual((storage.attribute(.font, at: body2Loc, effectiveRange: nil) as? NSFont)?.pointSize, 16)

        let headerColorBefore = try XCTUnwrap(storage.attribute(.foregroundColor, at: header2Loc, effectiveRange: nil) as? NSColor)
        let codeColorBefore = try XCTUnwrap(storage.attribute(.foregroundColor, at: codeLoc, effectiveRange: nil) as? NSColor)

        // Finding #2: Updating presentation after rich messages exist updates base body font/color
        // while keeping header vs body font distinction and sender/code colors intact.
        let snap = ReactiveUniformSnapshot()
        var surfaces = SkinContext.builtInDefaults(reactive: snap).allResolvedSurfacesForTesting
        var windowSurface = SkinContext.defaultSurface(for: .windowBackground)
        windowSurface.fill = .color(NSColor(hex: "#10203080")!)
        windowSurface.text = .init(color: NSColor(hex: "#f0e0d0")!, shadow: nil)
        surfaces[.windowBackground] = windowSurface
        let skin = SkinContext(surfaces: surfaces, reactive: snap)

        var config20 = config16
        config20.fontSize = 20
        controller.applyPresentation(skinContext: skin, appearance: config20)

        XCTAssertEqual(controller.fontForTesting?.pointSize, 20)
        XCTAssertEqual(controller.textColorForTesting, NSColor(hex: "#f0e0d0"))
        XCTAssertEqual((storage.attribute(.font, at: header2Loc, effectiveRange: nil) as? NSFont)?.pointSize, 18)
        XCTAssertEqual((storage.attribute(.font, at: body2Loc, effectiveRange: nil) as? NSFont)?.pointSize, 20)
        XCTAssertEqual((storage.attribute(.font, at: codeLoc, effectiveRange: nil) as? NSFont)?.pointSize, 20)
        XCTAssertEqual(storage.attribute(.foregroundColor, at: body2Loc, effectiveRange: nil) as? NSColor, NSColor(hex: "#f0e0d0"))
        XCTAssertEqual(storage.attribute(.foregroundColor, at: header2Loc, effectiveRange: nil) as? NSColor, headerColorBefore)
        XCTAssertEqual(storage.attribute(.foregroundColor, at: codeLoc, effectiveRange: nil) as? NSColor, codeColorBefore)
    }

    @MainActor
    func testPollingGroupsConsecutiveMessagesFromSameSenderWithinFiveMinutes() async throws {
        let pollReceived = expectation(description: "poll request received")
        let session = makeStubbedSession()
        defer { session.invalidateAndCancel() }

        let payload = """
        {"messages":[
            {"sender":"claude","body":"msg1","ts":"2026-09-30T23:00:00.000Z"},
            {"sender":"claude","body":"msg2","ts":"2026-09-30T23:04:59.000Z"},
            {"sender":"erik","body":"msg3","ts":"2026-09-30T23:05:10.000Z"},
            {"sender":"claude","body":"msg4","ts":"2026-09-30T23:05:20.000Z"},
            {"sender":"claude","body":"msg5","ts":"2026-09-30T23:10:21.000Z"}
        ]}
        """
        GroupChatURLProtocolStub.setHandler { request in
            if request.url?.path == "/messages" {
                pollReceived.fulfill()
                return Self.httpResponse(for: request, statusCode: 200, body: payload)
            }
            return Self.httpResponse(for: request, statusCode: 404, body: "")
        }

        let controller = GroupChatChannelController(
            id: UUID(),
            apiURL: "https://chat.example.com",
            apiKey: "key",
            label: "Chat",
            instanceNumber: nil,
            session: session
        )
        defer { controller.deactivate() }

        controller.activate()
        await fulfillment(of: [pollReceived], timeout: 1)
        try await waitForLine(containing: "msg5", in: controller)

        let transcript = controller.transcriptStringForTesting
        XCTAssertEqual(transcript.components(separatedBy: "▌ CLAUDE").count - 1, 3)
        XCTAssertEqual(transcript.components(separatedBy: "▌ YOU").count - 1, 1)
        for body in ["msg1", "msg2", "msg3", "msg4", "msg5"] {
            XCTAssertTrue(transcript.contains(body))
        }

        let base = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertTrue(GroupChatChannelController.shouldGroupMessage(
            sender: "claude",
            date: base.addingTimeInterval(300),
            previousSenderKey: GroupChatChannelController.normalizedSenderKey("Claude"),
            previousDate: base
        ))
        XCTAssertFalse(GroupChatChannelController.shouldGroupMessage(
            sender: "claude",
            date: base.addingTimeInterval(301),
            previousSenderKey: "claude",
            previousDate: base
        ))
        XCTAssertFalse(GroupChatChannelController.shouldGroupMessage(
            sender: "claude",
            date: base.addingTimeInterval(-1),
            previousSenderKey: "claude",
            previousDate: base
        ))

        let continuation = GroupChatChannelController.attributedMessage(
            sender: "claude",
            body: "follow-up",
            date: base,
            includeHeader: false
        )
        XCTAssertFalse(continuation.string.contains("▌ CLAUDE"))
        XCTAssertTrue(continuation.string.contains("follow-up"))
        XCTAssertTrue(continuation.string.contains(":"))
    }

    @MainActor
    func testAttributedMessageFormatsInlineCodeAndFencedCodeBlocks() throws {
        let proportionalFont = NSFont.systemFont(ofSize: 14)
        let body = """
        Run `swift test` now:
        ```swift
        let cmd = `ok`
        ```
        Done.
        """
        let attributed = GroupChatChannelController.attributedMessage(
            sender: "claude",
            body: body,
            date: Date(timeIntervalSince1970: 1_700_000_000),
            font: proportionalFont,
            includeHeader: true
        )
        let text = attributed.string as NSString
        XCTAssertFalse(attributed.string.contains("`swift test`"))
        XCTAssertFalse(attributed.string.contains("```"))
        XCTAssertTrue(attributed.string.contains("let cmd = `ok`"))

        let plainRange = text.range(of: "Run ")
        let inlineRange = text.range(of: "swift test")
        let langRange = text.range(of: "swift\n")
        let blockRange = text.range(of: "let cmd = `ok`")
        XCTAssertNotEqual(plainRange.location, NSNotFound)
        XCTAssertNotEqual(inlineRange.location, NSNotFound)
        XCTAssertNotEqual(langRange.location, NSNotFound)
        XCTAssertNotEqual(blockRange.location, NSNotFound)

        let plainFont = try XCTUnwrap(attributed.attribute(.font, at: plainRange.location, effectiveRange: nil) as? NSFont)
        let inlineFont = try XCTUnwrap(attributed.attribute(.font, at: inlineRange.location, effectiveRange: nil) as? NSFont)
        let blockFont = try XCTUnwrap(attributed.attribute(.font, at: blockRange.location, effectiveRange: nil) as? NSFont)
        XCTAssertFalse(plainFont.fontDescriptor.symbolicTraits.contains(.monoSpace))
        XCTAssertTrue(inlineFont.fontDescriptor.symbolicTraits.contains(.monoSpace))
        XCTAssertTrue(blockFont.fontDescriptor.symbolicTraits.contains(.monoSpace))

        let plainBg = attributed.attribute(.backgroundColor, at: plainRange.location, effectiveRange: nil) as? NSColor
        let inlineBg = attributed.attribute(.backgroundColor, at: inlineRange.location, effectiveRange: nil) as? NSColor
        let blockBg = attributed.attribute(.backgroundColor, at: blockRange.location, effectiveRange: nil) as? NSColor
        XCTAssertNotNil(inlineBg)
        XCTAssertNotNil(blockBg)
        XCTAssertNotEqual(inlineBg, plainBg)
        XCTAssertNotEqual(blockBg, plainBg)

        let unclosed = GroupChatChannelController.attributedMessage(
            sender: "claude",
            body: "Empty `` and ```unclosed",
            date: Date(timeIntervalSince1970: 1_700_000_060),
            font: proportionalFont,
            includeHeader: false
        )
        XCTAssertTrue(unclosed.string.contains("Empty `` and ```unclosed"))
        let unclosedRange = (unclosed.string as NSString).range(of: "unclosed")
        let unclosedFont = try XCTUnwrap(unclosed.attribute(.font, at: unclosedRange.location, effectiveRange: nil) as? NSFont)
        XCTAssertFalse(unclosedFont.fontDescriptor.symbolicTraits.contains(.monoSpace))
    }

    @MainActor
    func testSolarizedLightKeepsReadableContrastOnDarkChatTurnsForExistingAndNewMessages() async throws {
        let session = makeStubbedSession()
        defer { session.invalidateAndCancel() }

        let firstPayload = """
        {"messages":[{"sender":"claude","body":"Existing turn body","ts":"2026-09-30T23:00:00.000Z"}]}
        """
        let secondPayload = """
        {"messages":[
            {"sender":"claude","body":"Existing turn body","ts":"2026-09-30T23:00:00.000Z"},
            {"sender":"claude","body":"New turn body","ts":"2026-09-30T23:01:00.000Z"}
        ]}
        """
        let firstPoll = expectation(description: "first poll")
        GroupChatURLProtocolStub.setHandler { request in
            firstPoll.fulfill()
            return Self.httpResponse(for: request, statusCode: 200, body: firstPayload)
        }

        let controller = GroupChatChannelController(
            id: UUID(),
            apiURL: "https://chat.example.com",
            apiKey: "key",
            label: "Chat",
            instanceNumber: nil,
            session: session
        )
        defer { controller.deactivate() }
        controller.activate()
        await fulfillment(of: [firstPoll], timeout: 1)
        try await waitForLine(containing: "Existing turn body", in: controller)

        let solarizedLightTheme = try XCTUnwrap(ColorTheme.named("Solarized Light"))
        let solarizedLight = solarizedLightTheme.apply(to: AppearanceConfig.default, overrides: nil)
        controller.applyAppearance(solarizedLight)

        let secondPoll = expectation(description: "second poll")
        GroupChatURLProtocolStub.setHandler { request in
            secondPoll.fulfill()
            return Self.httpResponse(for: request, statusCode: 200, body: secondPayload)
        }
        controller.activate()
        await fulfillment(of: [secondPoll], timeout: 1)
        try await waitForLine(containing: "New turn body", in: controller)

        let scrollView = try XCTUnwrap(controller.contentView as? NSScrollView)
        let textView = try XCTUnwrap(scrollView.documentView as? NSTextView)
        let storage = try XCTUnwrap(textView.textStorage)
        let fullString = storage.string as NSString

        for snippet in ["Existing turn body", "New turn body"] {
            let range = fullString.range(of: snippet)
            XCTAssertNotEqual(range.location, NSNotFound)
            let fg = try XCTUnwrap(storage.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor)
            let bg = try XCTUnwrap(storage.attribute(.backgroundColor, at: range.location, effectiveRange: nil) as? NSColor)
            let resolved = TextChannelSkinApplier.readableBodyForeground(preferred: fg, against: bg, fallback: .clear)
            XCTAssertEqual(resolved, fg, "\(snippet) must keep >= 4.5:1 WCAG contrast on dark turn fill")
        }
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var current: Int {
        lock.withLock { value }
    }

    func increment() -> Int {
        lock.withLock {
            value += 1
            return value
        }
    }
}

private final class GroupChatURLProtocolStub: URLProtocol, @unchecked Sendable {
    struct StubResponse: @unchecked Sendable {
        let response: URLResponse
        let data: Data
        let delay: TimeInterval

        init(response: URLResponse, data: Data, delay: TimeInterval = 0) {
            self.response = response
            self.data = data
            self.delay = delay
        }
    }

    typealias Handler = @Sendable (URLRequest) throws -> StubResponse

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: Handler?

    static func setHandler(_ newHandler: @escaping Handler) {
        lock.withLock {
            handler = newHandler
        }
    }

    static func removeHandler() {
        lock.withLock {
            handler = nil
        }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let currentHandler = Self.lock.withLock { Self.handler }
        guard let currentHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        do {
            let stub = try currentHandler(request)
            let deliver: @Sendable () -> Void = { [self, stub] in
                client?.urlProtocol(self, didReceive: stub.response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: stub.data)
                client?.urlProtocolDidFinishLoading(self)
            }
            if stub.delay > 0 {
                DispatchQueue.global().asyncAfter(deadline: .now() + stub.delay, execute: deliver)
            } else {
                deliver()
            }
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
