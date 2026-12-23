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
        for command in ["env -u {TEST,/usr/bin/printf,-s} claude", "claude \"$SHELL\"",
                        "claude 'unclosed", "claude --name a\0b", "/bin/sh\0/claude", "$BIN/claude",
                        "'/bin/claude", "/bin/sh||/opt/claude", "claude --name ${(@s: :)ROLE}"] {
            assertBridgeDelivery(command, eligible: false)
        }
    }

    @MainActor
    func testBridgeParsesOptionArityBeforeSelectingInteractiveMode() {
        for command in ["codex --profile sandbox", "codex --profile=sandbox", "codex -psandbox",
                        "codex --enable shell_tool resume --last", "codex --disable=shell_tool",
                        "codex --disable shell_tool --enable=shell_tool", "codex -p sandbox",
                        "codex resume --all --include-non-interactive", "codex -- review", "codex -- exec",
                        "codex resume abc -- hello", "codex fork --last -- hello",
                        "codex -i one.png two.png three.png", "codex --image one.png two.png --no-alt-screen resume --last",
                        "claude --name=mcp", "claude --resume mcp", "claude --add-dir src mcp --continue",
                        "claude --allowed-tools Read mcp --resume", "claude --model sonnet --continue",
                        "claude --add-dir=mcp --continue", "claude --tools=", "claude --name '$HOME'", "claude --name \\$HOME"] {
            assertBridgeDelivery(command, eligible: true)
        }
        for command in ["codex --enable shell_tool sandbox /bin/sh", "codex --disable shell_tool sandbox /bin/sh",
                        "codex --enable=shell_tool sandbox /bin/sh", "codex --disable=shell_tool sandbox",
                        "codex -psandbox exec test", "codex --enable shell_tool exec", "codex --profile=sandbox review",
                        "codex exec --", "codex e --", "codex -- sandbox /bin/sh",
                        "codex first -- second", "codex resume abc first -- second",
                        "codex --image=one.png exec", "codex -i one.png --no-alt-screen exec",
                        "codex --unknown value sandbox /bin/sh", "codex --enable", "claude --add-dir",
                        "claude mcp serve --", "claude --add-dir src --continue mcp serve", "claude --add-dir=src mcp serve",
                        "claude --allowed-tools=Read mcp serve", "claude mcp serve", "claude -ptext"] {
            assertBridgeDelivery(command, eligible: false)
        }
    }

    @MainActor
    func testBridgeRespectsEnvironmentWrapperBoundaries() {
        for command in ["env -C / claude", "env -P /opt/homebrew/bin claude", "env -iuTEST /opt/homebrew/bin/claude",
                        "env - /opt/homebrew/bin/claude", "ROLE=test exec claude", "env -iC/ -P/bin ./bin/claude",
                        "env -- ROLE=test claude", "env -uTEST claude", "env --unset=TEST bin/claude",
                        "env --chdir=/ claude", "env --chdir / --unset TEST claude", "env -v claude",
                        "exec env -i -u TEST claude"] {
            assertBridgeDelivery(command, eligible: true)
        }
        for command in ["env -- -i claude", "env ROLE=test -i claude", "env -C claude", "env -P '' claude",
                        "env -iu=TEST claude", "env -u\u{301}TEST claude", "env -\u{301}/bin/claude",
                        "env --unset=\u{301}TEST claude", "env -S 'sh -c' claude", "exec exec claude",
                        "env --chdir= claude", "env -C -- claude", "env -P -i claude",
                        "env -C claude /bin/sh", "env -uclaude /bin/sh", "env -P /bin/claude /bin/sh"] {
            assertBridgeDelivery(command, eligible: false)
        }
    }

    @MainActor
    func testBridgeRequiresInteractiveEntryPointsForOtherAgents() {
        for command in ["gemini -i test", "gemini --prompt-interactive=test", "openclaw tui",
                        "gemini --sandbox=false -i test", "openclaw tui", "openclaw attach",
                        "openclaw attach --session main", "openclaw --profile gateway tui --local", "openclaw resume --handoff payload",
                        "ollama run llama3.2", "ollama --think=false run llama3.2",
                        "ollama --think=high run llama3.2", "ollama run llama3.2 --verbose=false",
                        "ollama run -- llama3.2", "clawed", "clawed-cli"] {
            assertBridgeDelivery(command, eligible: true)
        }
        for command in ["gemini -p test", "gemini --prompt test", "gemini --prompt=test", "gemini --acp",
                        "gemini --experimental-acp", "gemini mcp list", "openclaw gateway run", "openclaw status",
                        "openclaw attach --print-config", "openclaw attach --executable /bin/sh",
                        "ollama serve", "ollama list", "ollama run", "ollama run llama3.2 hello",
                        "ollama run llama3.2 -- hello"] {
            assertBridgeDelivery(command, eligible: false)
        }
    }

    @MainActor
    private func assertBridgeDelivery(_ command: String, eligible: Bool) {
        for type in [ChannelType.ssh, .agentDirect, .agentAPI] {
            let channelManager = ChannelManager(configService: ConfigService())
            let terminal = MockTerminalProcess()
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

            let context = "\(type.rawValue) \(command.debugDescription)"
            XCTAssertEqual(result, eligible, context)
            XCTAssertEqual(terminal.sentBytes, eligible ? [Array("status\n".utf8)] : [], context)
            XCTAssertEqual(bridge.commandHistory.count, eligible ? 1 : 0, context)
            if !eligible {
                XCTAssertTrue(bridge.lastLines(10).joined().contains("No active agent channels"), context)
            }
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
        for (executable, arguments) in [
            ("/usr/bin/env", ["'claude'"]), ("/usr/bin/env", ["claude --resume"]),
            ("/bin/bash", ["-lc", "exec claude --resume"]), ("/bin/zsh", ["-lc", "exec claude --resume "]),
            ("/bin/zsh", ["-lc", "exec  claude --resume"]), ("/bin/zsh", ["-lc", "exec claude"]),
        ] {
            XCTAssertFalse(SessionProfile.isBridgeEligibleAgentLaunch(command: executable, arguments: arguments))
        }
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
