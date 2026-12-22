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
        var included: [MockChannelController] = []
        for type in [ChannelType.agentDirect, .agentAPI, .mcp] {
            let channel = channelManager.createChannel(type: type, role: type.rawValue, workingDirectory: nil) {
                id, type, label, instanceNumber, _ in
                MockChannelController(
                    id: id,
                    type: type,
                    label: label,
                    instanceNumber: instanceNumber,
                    state: .active
                )
            } as! MockChannelController
            included.append(channel)
        }
        for type in [ChannelType.shell, .groupChat, .bridge] {
            _ = channelManager.createChannel(type: type, role: type.rawValue, workingDirectory: nil) {
                id, type, label, instanceNumber, _ in
                MockChannelController(
                    id: id,
                    type: type,
                    label: label,
                    instanceNumber: instanceNumber,
                    state: .active
                )
            }
        }
        let disconnected = channelManager.createChannel(
            type: .agentDirect,
            role: "Disconnected",
            workingDirectory: nil
        ) { id, type, label, instanceNumber, _ in
            MockChannelController(
                id: id,
                type: type,
                label: label,
                instanceNumber: instanceNumber,
                state: .disconnected
            )
        } as! MockChannelController
        let bridge = BridgeChannelController(id: UUID(), channelManager: channelManager, instanceNumber: nil)
        var result: Bool?

        bridge.submitInput("status") { result = $0 }
        included.forEach { $0.finishSubmission(succeeded: true) }

        XCTAssertEqual(result, true)
        XCTAssertTrue(included.allSatisfy { $0.sentInputs == ["status"] })
        XCTAssertTrue(disconnected.sentInputs.isEmpty)
    }

    func testSSHBridgeEligibilityRequiresAnUnadornedClaudeExecutable() {
        let accepted = ["claude", "/opt/homebrew/bin/claude", "~/bin/claude"]
        let rejected = [
            "", "/bin/zsh", "bash", "claude mcp serve", "claude --print status",
            "codex sandbox /bin/sh", "env claude", "exec claude", "claude; /bin/sh",
            "/bin/sh||/opt/homebrew/bin/claude", "sh>/tmp/claude",
        ]

        for command in accepted {
            XCTAssertTrue(SessionProfile.isBridgeEligibleSSHAgentCommand(command), command)
        }
        for command in rejected {
            XCTAssertFalse(SessionProfile.isBridgeEligibleSSHAgentCommand(command), command)
        }
    }
}
