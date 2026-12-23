import XCTest
@testable import Holoscape

final class BridgeChannelTests: XCTestCase {

    @MainActor
    func testDisplayLabelWithoutInstance() {
        let configService = ConfigService()
        let channelManager = ChannelManager(configService: configService)
        let controller = BridgeChannelController(id: UUID(), channelManager: channelManager, instanceNumber: nil)
        XCTAssertEqual(controller.displayLabel, "Bridge")
    }

    @MainActor
    func testDisplayLabelWithInstance() {
        let configService = ConfigService()
        let channelManager = ChannelManager(configService: configService)
        let controller = BridgeChannelController(id: UUID(), channelManager: channelManager, instanceNumber: 2)
        XCTAssertEqual(controller.displayLabel, "Bridge 2")
    }

    @MainActor
    func testNumberedBridgeCustomLabelIsExactPresentationValue() {
        let channelManager = ChannelManager(configService: ConfigService())
        let controller = BridgeChannelController(id: UUID(), channelManager: channelManager, instanceNumber: 2)

        controller.setCustomDisplayLabel("Build")

        XCTAssertEqual(controller.displayLabel, "Build")
    }

    @MainActor
    func testChannelTypeIsBridge() {
        let configService = ConfigService()
        let channelManager = ChannelManager(configService: configService)
        let controller = BridgeChannelController(id: UUID(), channelManager: channelManager, instanceNumber: nil)
        XCTAssertEqual(controller.channelType, .bridge)
    }

    @MainActor
    func testInitialStateIsActive() {
        let configService = ConfigService()
        let channelManager = ChannelManager(configService: configService)
        let controller = BridgeChannelController(id: UUID(), channelManager: channelManager, instanceNumber: nil)
        XCTAssertEqual(controller.state, .active)
        XCTAssertNotNil(controller.activatedAt)
    }

    @MainActor
    func testBridgeRejectsOrdinarySSHLoginShellRegardlessOfAgentLikeLabel() {
        let channelManager = ChannelManager(configService: ConfigService())
        let terminal = MockTerminalProcess()
        let profile = SessionProfile(
            label: "Claude",
            connection: .ssh,
            command: "exec ${SHELL:-/bin/zsh} -l",
            directory: "~",
            host: "mini.local",
            user: "erik"
        )
        let ssh = channelManager.createChannel(type: .ssh, role: profile.label, workingDirectory: nil) {
            id, _, _, instanceNumber, _ in
            SSHChannelController(
                id: id,
                profile: profile,
                instanceNumber: instanceNumber,
                terminal: terminal
            )
        }
        ssh.activate()
        ssh.setCustomDisplayLabel("Claude Architect")
        let bridge = BridgeChannelController(id: UUID(), channelManager: channelManager, instanceNumber: nil)
        var result: Bool?

        bridge.submitInput("status") { result = $0 }

        XCTAssertEqual(result, false)
        XCTAssertTrue(terminal.sentBytes.isEmpty)
        XCTAssertEqual(bridge.commandHistory.count, 0)
        XCTAssertTrue(bridge.lastLines(10).joined(separator: "\n").contains("No active agent channels"))
    }

    @MainActor
    func testBridgeRejectsRestoredSSHLoginProfile() throws {
        let channelManager = ChannelManager(configService: ConfigService())
        let appDelegate = AppDelegate()
        appDelegate.channelManagerRef = channelManager
        let metadata = ChannelMetadata(
            id: UUID(), type: .ssh, role: "Claude", workingDirectory: "~",
            host: "mini.local", user: "erik", command: "exec ${SHELL:-/bin/zsh} -l"
        )
        let restored = try XCTUnwrap(appDelegate.createChannelFromMetadata(metadata) as? SSHChannelController)
        let terminal = MockTerminalProcess()
        let restoredWithTerminal = channelManager.createChannel(
            type: .ssh, role: restored.profile.label, workingDirectory: nil
        ) { id, _, _, instanceNumber, _ in
            SSHChannelController(
                id: id, profile: restored.profile,
                instanceNumber: instanceNumber, terminal: terminal
            )
        }
        restoredWithTerminal.activate()
        let bridge = BridgeChannelController(id: UUID(), channelManager: channelManager, instanceNumber: nil)
        var result: Bool?

        bridge.submitInput("status") { result = $0 }

        XCTAssertEqual(result, false)
        XCTAssertTrue(terminal.sentBytes.isEmpty)
        XCTAssertEqual(bridge.commandHistory.count, 0)
    }

    @MainActor
    func testBridgeSubmitsExactlyOnceToExplicitSSHClaudeLaunch() {
        let channelManager = ChannelManager(configService: ConfigService())
        let terminal = MockTerminalProcess()
        let profile = SessionProfile(
            label: "Remote agent",
            connection: .ssh,
            command: "claude",
            directory: "~/projects/holoscape",
            host: "mini.local",
            user: "erik"
        )
        let ssh = channelManager.createChannel(type: .ssh, role: profile.label, workingDirectory: nil) {
            id, _, _, instanceNumber, _ in
            SSHChannelController(
                id: id,
                profile: profile,
                instanceNumber: instanceNumber,
                terminal: terminal
            )
        }
        ssh.activate()
        let bridge = BridgeChannelController(id: UUID(), channelManager: channelManager, instanceNumber: nil)
        var result: Bool?

        bridge.submitInput("status") { result = $0 }

        XCTAssertEqual(result, true)
        XCTAssertEqual(terminal.sentBytes, [Array("status\n".utf8)])
        XCTAssertEqual(bridge.commandHistory.count, 1)
    }

    @MainActor
    func testBridgeRejectsCompoundSSHCommandEndingInClaude() {
        let channelManager = ChannelManager(configService: ConfigService())
        let terminal = MockTerminalProcess()
        let profile = SessionProfile(
            label: "Remote shell",
            connection: .ssh,
            command: "/bin/sh||/opt/homebrew/bin/claude",
            directory: "~",
            host: "mini.local",
            user: "erik"
        )
        let ssh = channelManager.createChannel(type: .ssh, role: profile.label, workingDirectory: nil) {
            id, _, _, instanceNumber, _ in
            SSHChannelController(
                id: id,
                profile: profile,
                instanceNumber: instanceNumber,
                terminal: terminal
            )
        }
        ssh.activate()
        let bridge = BridgeChannelController(id: UUID(), channelManager: channelManager, instanceNumber: nil)
        var result: Bool?

        bridge.submitInput("status") { result = $0 }

        XCTAssertEqual(result, false)
        XCTAssertTrue(terminal.sentBytes.isEmpty)
        XCTAssertEqual(bridge.commandHistory.count, 0)
    }

    @MainActor
    func testBridgeRejectsShellExpansionAcrossTerminalAgentChannels() {
        for type in [ChannelType.ssh, .agentDirect, .agentAPI] {
            let channelManager = ChannelManager(configService: ConfigService())
            let terminal = MockTerminalProcess()
            let command = "env -u {TEST,/usr/bin/printf,-s} claude"
            let channel: any ChannelController
            switch type {
            case .ssh:
                let profile = SessionProfile(
                    label: "Remote agent", connection: .ssh, command: command,
                    directory: "~", host: "mini.local", user: "erik"
                )
                channel = channelManager.createChannel(type: type, role: profile.label, workingDirectory: nil) {
                    id, _, _, instanceNumber, _ in
                    SSHChannelController(
                        id: id, profile: profile, instanceNumber: instanceNumber, terminal: terminal
                    )
                }
            case .agentDirect, .agentAPI:
                channel = channelManager.createChannel(type: type, role: type.rawValue, workingDirectory: nil) {
                    id, _, label, instanceNumber, _ in
                    AgentChannelController(
                        id: id,
                        authType: type == .agentAPI ? .apiKey("test-key") : .oauth,
                        workingDirectory: nil,
                        userLabel: label,
                        instanceNumber: instanceNumber,
                        command: command,
                        terminal: terminal
                    )
                }
            case .shell, .groupChat, .mcp, .bridge:
                XCTFail("Unsupported test channel type: \(type)")
                continue
            }
            channel.activate()
            let bridge = BridgeChannelController(id: UUID(), channelManager: channelManager, instanceNumber: nil)
            var result: Bool?

            bridge.submitInput("status") { result = $0 }

            XCTAssertEqual(result, false, type.rawValue)
            XCTAssertTrue(terminal.sentBytes.isEmpty, type.rawValue)
            XCTAssertEqual(bridge.commandHistory.count, 0, type.rawValue)
        }
    }

    @MainActor
    func testBridgeRejectsLocalShellMisclassifiedAsDirectAgent() {
        let channelManager = ChannelManager(configService: ConfigService())
        let terminal = MockTerminalProcess()
        let channel = channelManager.createChannel(
            type: .agentDirect,
            role: "Local shell",
            workingDirectory: nil
        ) { id, _, label, instanceNumber, _ in
            AgentChannelController(
                id: id,
                authType: .oauth,
                workingDirectory: nil,
                userLabel: label,
                instanceNumber: instanceNumber,
                command: "/bin/sh",
                terminal: terminal
            )
        }
        channel.activate()
        let bridge = BridgeChannelController(id: UUID(), channelManager: channelManager, instanceNumber: nil)
        var result: Bool?

        bridge.submitInput("status") { result = $0 }

        XCTAssertEqual(result, false)
        XCTAssertTrue(terminal.sentBytes.isEmpty)
        XCTAssertEqual(bridge.commandHistory.count, 0)
    }

    @MainActor
    func testBridgeRetainsDirectAPIAndMCPDeliveryWhileExcludingOtherTypes() {
        let channelManager = ChannelManager(configService: ConfigService())
        let directTerminal = MockTerminalProcess()
        let apiTerminal = MockTerminalProcess()
        let direct = channelManager.createChannel(type: .agentDirect, role: "Direct", workingDirectory: nil) {
            id, _, label, instanceNumber, _ in
            AgentChannelController(
                id: id, authType: .oauth, workingDirectory: nil, userLabel: label,
                instanceNumber: instanceNumber, command: " \t ", terminal: directTerminal
            )
        }
        let api = channelManager.createChannel(type: .agentAPI, role: "API", workingDirectory: nil) {
            id, _, label, instanceNumber, _ in
            AgentChannelController(
                id: id, authType: .apiKey("test-key"), workingDirectory: nil, userLabel: label,
                instanceNumber: instanceNumber, command: "claude --resume", terminal: apiTerminal
            )
        }
        let mcp = channelManager.createChannel(type: .mcp, role: "MCP", workingDirectory: nil) {
            id, type, label, instanceNumber, _ in
            MockChannelController(
                id: id, type: type, label: label, instanceNumber: instanceNumber, state: .active
            )
        } as! MockChannelController
        for type in [ChannelType.shell, .groupChat, .bridge] {
            _ = channelManager.createChannel(type: type, role: type.rawValue, workingDirectory: nil) {
                id, type, label, instanceNumber, _ in
                MockChannelController(
                    id: id, type: type, label: label, instanceNumber: instanceNumber, state: .active
                )
            }
        }
        let disconnectedTerminal = MockTerminalProcess()
        let disconnected = channelManager.createChannel(
            type: .agentDirect,
            role: "Disconnected",
            workingDirectory: nil
        ) { id, _, label, instanceNumber, _ in
            AgentChannelController(
                id: id, authType: .oauth, workingDirectory: nil, userLabel: label,
                instanceNumber: instanceNumber, command: "claude", terminal: disconnectedTerminal
            )
        }
        direct.activate()
        api.activate()
        let bridge = BridgeChannelController(id: UUID(), channelManager: channelManager, instanceNumber: nil)
        var result: Bool?

        bridge.submitInput("status") { result = $0 }
        mcp.finishSubmission(succeeded: true)

        XCTAssertEqual(result, true)
        XCTAssertEqual(directTerminal.sentBytes, [Array("status\n".utf8)])
        XCTAssertEqual(apiTerminal.sentBytes, [Array("status\n".utf8)])
        XCTAssertEqual(mcp.sentInputs, ["status"])
        XCTAssertEqual(disconnected.state, .disconnected)
        XCTAssertTrue(disconnectedTerminal.sentBytes.isEmpty)
    }

    @MainActor
    func testBridgeWithOnlyDisconnectedAgentReportsNoRecipients() {
        let channelManager = ChannelManager(configService: ConfigService())
        let terminal = MockTerminalProcess()
        _ = channelManager.createChannel(type: .agentDirect, role: "Disconnected", workingDirectory: nil) {
            id, _, label, instanceNumber, _ in
            AgentChannelController(
                id: id, authType: .oauth, workingDirectory: nil, userLabel: label,
                instanceNumber: instanceNumber, command: "claude", terminal: terminal
            )
        }
        let bridge = BridgeChannelController(id: UUID(), channelManager: channelManager, instanceNumber: nil)
        var result: Bool?

        bridge.submitInput("status") { result = $0 }

        XCTAssertEqual(result, false)
        XCTAssertTrue(terminal.sentBytes.isEmpty)
        XCTAssertEqual(bridge.commandHistory.count, 0)
        XCTAssertTrue(bridge.lastLines(10).joined(separator: "\n").contains("No active agent channels"))
    }

    func testSSHBridgeEligibilityRequiresASafeInteractiveAgentLaunch() {
        let accepted = [
            "claude", "/opt/homebrew/bin/claude", "~/bin/claude", "claude --resume",
            "exec claude", "env claude", "env ROLE=test claude --continue",
            "env -u ANTHROPIC_API_KEY claude --resume", "env -- /opt/homebrew/bin/claude",
            "env -uTEST claude", "env --unset=TEST claude", "ROLE=test claude",
            "'~/bin/claude' --resume", "./node_modules/.bin/claude --resume", "bin/claude",
            "claude --name mcp", "claude --resume mcp", "codex --profile sandbox", "codex resume",
        ]
        let rejected = [
            "", "/bin/zsh", "bash", "claude mcp serve", "claude --print status",
            "claude; /bin/sh",
            "/bin/sh||/opt/homebrew/bin/claude", "sh>/tmp/claude", "claude/",
            "--help/claude", "-o/claude", "\u{000B}claude", "\u{00A0}claude",
            "/bin/sh\0/claude", "\"/bin/sh\" -l", "${SHELL:-/bin/sh} -l",
            "env /tmp/NAME=/bin/claude /bin/sh -i", "codex sandbox /bin/sh",
            "codex -- sandbox /bin/sh", "claude --model sonnet mcp serve",
            "claude --model sonnet --print status", "codex app-server",
            "env -u {TEST,/usr/bin/printf,-s} claude",
            "env /tmp/VAR=\u{0301}/opt/claude /usr/bin/printf ok",
        ]

        for command in accepted {
            XCTAssertTrue(SessionProfile.isBridgeEligibleSSHAgentCommand(command), command)
        }
        for command in rejected {
            XCTAssertFalse(SessionProfile.isBridgeEligibleSSHAgentCommand(command), command)
        }
    }

    func testBrokerLaunchEligibilityUsesActualExecutableAndKnownGeneratedWrapper() {
        XCTAssertFalse(SessionProfile.isBridgeEligibleAgentLaunch(command: "/bin/sh", arguments: []))
        XCTAssertFalse(SessionProfile.isBridgeEligibleAgentLaunch(
            command: "/bin/zsh", arguments: ["-lc", "exec /bin/sh -l"]
        ))
        XCTAssertTrue(SessionProfile.isBridgeEligibleAgentLaunch(
            command: "/bin/zsh", arguments: ["-lc", "exec claude --resume"]
        ))
        XCTAssertTrue(SessionProfile.isBridgeEligibleAgentLaunch(
            command: "/usr/bin/env", arguments: ["claude"]
        ))
    }

    @MainActor
    func testFreshReplacementRecomputesEligibilityFromTheProcessItLaunches() {
        let shell = AgentChannelController(
            id: UUID(), authType: .oauth, workingDirectory: nil, userLabel: "Saved agent",
            instanceNumber: nil, command: "/bin/sh", bridgeDeliveryEligible: true,
            terminal: MockTerminalProcess()
        )
        let agent = AgentChannelController(
            id: UUID(), authType: .oauth, workingDirectory: nil, userLabel: "Saved shell",
            instanceNumber: nil, command: "claude", bridgeDeliveryEligible: false,
            terminal: MockTerminalProcess()
        )

        shell.activate()
        agent.activate()

        XCTAssertFalse(shell.isBridgeDeliveryEligible)
        XCTAssertTrue(agent.isBridgeDeliveryEligible)
    }
}
