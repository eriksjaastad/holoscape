import Foundation

enum ConnectionType: String, Codable, Sendable {
    case local
    case ssh
    case mcp
    case agentChat
    case bridge
}

struct SessionProfile: Codable, Equatable, Sendable {
    var label: String
    var connection: ConnectionType
    var command: String
    var directory: String
    var host: String?
    var user: String?
    var endpoint: String?     // MCP server URL
    var apiURL: String?       // Agent Chat API URL
    var apiKeyEnv: String?    // Env var name for Agent Chat API key

    /// Fill in missing SSH fields from defaults.
    func resolved(with defaults: SSHDefaults?) -> SessionProfile {
        guard connection == .ssh, let defaults else { return self }
        var copy = self
        if copy.host == nil || copy.host?.isEmpty == true {
            copy.host = defaults.host
        }
        if copy.user == nil || copy.user?.isEmpty == true {
            copy.user = defaults.user
        }
        return copy
    }

    /// Bridge input is terminal text, so eligibility must come from a strict,
    /// literal supported-agent launch rather than a display label or channel type.
    static func isBridgeEligibleSSHAgentCommand(_ command: String) -> Bool {
        isBridgeEligibleAgentCommand(command, defaultCommand: nil)
    }

    static func isBridgeEligibleDirectAgentCommand(_ command: String) -> Bool {
        isBridgeEligibleAgentCommand(command, defaultCommand: "claude")
    }

    static func isBridgeEligibleAgentLaunch(command: String, arguments: [String]) -> Bool {
        guard !command.contains("\0"), !arguments.contains(where: { $0.contains("\0") }) else { return false }
        let executable = URL(fileURLWithPath: command).lastPathComponent.lowercased()
        if executable == "env" {
            guard let invocation = bridgeAgentInvocation(from: ["env"] + arguments) else { return false }
            return isBridgeEligibleAgentTokens(invocation.arguments, executable: invocation.executable)
        }
        if ["zsh", "bash", "sh"].contains(executable),
           arguments.count == 2,
           arguments[0] == "-lc",
           arguments[1].hasPrefix("exec ") {
            return isBridgeEligibleAgentCommand(String(arguments[1].dropFirst(5)), defaultCommand: nil)
        }
        return isBridgeEligibleAgentTokens(arguments, executable: command)
    }

    private static func isBridgeEligibleAgentCommand(_ command: String, defaultCommand: String?) -> Bool {
        let trimmingCharacters = defaultCommand == nil
            ? CharacterSet(charactersIn: " \t\n\r")
            : CharacterSet.whitespacesAndNewlines
        let trimmed = command.trimmingCharacters(in: trimmingCharacters)
        let source = trimmed.isEmpty ? defaultCommand : trimmed
        guard let source,
              let tokens = strictShellTokens(source),
              let invocation = bridgeAgentInvocation(from: tokens) else { return false }
        return isBridgeEligibleAgentTokens(invocation.arguments, executable: invocation.executable)
    }

    private static func bridgeAgentInvocation(from tokens: [String]) -> (executable: String, arguments: [String])? {
        var remaining = tokens
        if remaining.first == "exec" { remaining.removeFirst() }
        guard !remaining.isEmpty else { return nil }

        while let first = remaining.first, isEnvironmentAssignment(first) {
            remaining.removeFirst()
        }
        if let first = remaining.first, containsASCIIEquals(first) {
            return nil
        }

        if let first = remaining.first,
           URL(fileURLWithPath: first).lastPathComponent.lowercased() == "env" {
            remaining.removeFirst()
            guard parseEnvironmentOptions(&remaining) else { return nil }
        }

        guard let executable = remaining.first else { return nil }
        return (executable, Array(remaining.dropFirst()))
    }

    private static func parseEnvironmentOptions(_ remaining: inout [String]) -> Bool {
        while let first = remaining.first {
            if isEnvironmentAssignment(first) {
                remaining.removeFirst()
            } else if first.hasPrefix("--unset=") {
                guard isEnvironmentName(String(first.dropFirst("--unset=".count))) else { return false }
                remaining.removeFirst()
            } else if containsASCIIEquals(first) {
                return false
            } else if first == "--" || first == "-i" || first == "--ignore-environment" {
                remaining.removeFirst()
            } else if first == "-u" || first == "--unset" {
                guard remaining.count > 1, isEnvironmentName(remaining[1]) else { return false }
                remaining.removeFirst(2)
            } else if first.hasPrefix("-u"), first.count > 2 {
                guard isEnvironmentName(String(first.dropFirst(2))) else { return false }
                remaining.removeFirst()
            } else if first.hasPrefix("-") {
                return false
            } else {
                break
            }
        }
        return !remaining.isEmpty
    }

    private static func isBridgeEligibleAgentTokens(_ arguments: [String], executable: String) -> Bool {
        guard !executable.isEmpty,
              !executable.hasSuffix("/"),
              !executable.hasPrefix("-"),
              !executable.contains("\0") else { return false }
        let basename = URL(fileURLWithPath: executable).lastPathComponent.lowercased()
        guard supportedBridgeAgentExecutables.contains(basename),
              !arguments.contains(where: { $0.contains("\0") }) else { return false }

        if basename.hasPrefix("claude") {
            let lowered = arguments.map { $0.lowercased() }
            let optionEnd = lowered.firstIndex(of: "--") ?? lowered.endIndex
            if lowered[..<optionEnd].contains(where: { claudeNoninteractiveOptions.contains($0) }) {
                return false
            }
            if let command = firstPositionalArgument(
                in: arguments,
                optionsWithValues: claudeOptionsWithValues
            ), claudeNoninteractiveCommands.contains(command.lowercased()) {
                return false
            }
        }
        if basename.hasPrefix("codex") {
            let lowered = arguments.map { $0.lowercased() }
            let optionEnd = lowered.firstIndex(of: "--") ?? lowered.endIndex
            if lowered[..<optionEnd].contains(where: { codexNoninteractiveOptions.contains($0) }) {
                return false
            }
            if let command = firstPositionalArgument(
                in: arguments,
                optionsWithValues: codexOptionsWithValues
            ), codexNoninteractiveCommands.contains(command.lowercased()) {
                return false
            }
        }
        return true
    }

    private static func firstPositionalArgument(
        in arguments: [String],
        optionsWithValues: Set<String>
    ) -> String? {
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--" {
                return arguments.dropFirst(index + 1).first
            }
            if argument.hasPrefix("-") && argument != "-" {
                let option = argument.split(separator: "=", maxSplits: 1).first.map(String.init) ?? argument
                if !argument.contains("="), optionsWithValues.contains(option) {
                    guard index + 1 < arguments.count else { return nil }
                    index += 2
                } else {
                    index += 1
                }
                continue
            }
            return argument
        }
        return nil
    }

    private static func strictShellTokens(_ command: String) -> [String]? {
        enum Quote { case none, single, double }
        var quote = Quote.none
        var escaping = false
        var token = ""
        var tokens: [String] = []
        var tokenStarted = false

        for scalar in command.unicodeScalars {
            if scalar.value == 0 || scalar.value == 10 || scalar.value == 13 { return nil }
            let character = Character(String(scalar))
            if escaping {
                token.append(character)
                tokenStarted = true
                escaping = false
                continue
            }
            switch quote {
            case .single:
                if scalar.value == 39 { quote = .none } else { token.append(character) }
                tokenStarted = true
            case .double:
                if scalar.value == 34 {
                    quote = .none
                } else if scalar.value == 92 {
                    escaping = true
                } else if scalar.value == 36 || scalar.value == 96 {
                    return nil
                } else {
                    token.append(character)
                }
                tokenStarted = true
            case .none:
                switch scalar.value {
                case 32, 9:
                    if tokenStarted {
                        tokens.append(token)
                        token = ""
                        tokenStarted = false
                    }
                case 39:
                    quote = .single
                    tokenStarted = true
                case 34:
                    quote = .double
                    tokenStarted = true
                case 92:
                    escaping = true
                    tokenStarted = true
                case 33, 36, 38, 40, 41, 42, 59, 60, 62, 63, 91, 93, 96, 123, 124, 125:
                    return nil
                default:
                    guard !CharacterSet.whitespacesAndNewlines.contains(scalar),
                          !CharacterSet.controlCharacters.contains(scalar) else { return nil }
                    token.append(character)
                    tokenStarted = true
                }
            }
        }
        guard quote == .none, !escaping else { return nil }
        if tokenStarted { tokens.append(token) }
        return tokens
    }

    private static func isEnvironmentAssignment(_ token: String) -> Bool {
        let scalars = token.unicodeScalars
        guard let equals = scalars.firstIndex(where: { $0.value == 61 }), equals != scalars.startIndex else {
            return false
        }
        return isEnvironmentName(String(String.UnicodeScalarView(scalars[..<equals])))
    }

    private static func containsASCIIEquals(_ token: String) -> Bool {
        token.unicodeScalars.contains { $0.value == 61 }
    }

    private static func isEnvironmentName(_ name: String) -> Bool {
        let scalars = name.unicodeScalars
        guard let first = scalars.first,
              first.value == 95 || (65...90).contains(first.value) || (97...122).contains(first.value) else {
            return false
        }
        return scalars.dropFirst().allSatisfy { scalar in
            scalar.value == 95
                || (48...57).contains(scalar.value)
                || (65...90).contains(scalar.value)
                || (97...122).contains(scalar.value)
        }
    }

    /// Reject CLI modes that do not keep an interactive agent on terminal stdin;
    /// option values are skipped so a value named like a subcommand stays eligible.
    private static let claudeOptionsWithValues: Set<String> = [
        "--add-dir", "--agent", "--agents", "--allowedTools", "--allowed-tools",
        "--append-system-prompt", "--autocompact", "--betas", "--cloud", "--debug", "-d",
        "--debug-file", "--disallowedTools", "--disallowed-tools", "--effort", "--environment",
        "--fallback-model", "--file", "--from-pr", "--input-format", "--json-schema",
        "--max-budget-usd", "--mcp-config", "--model", "--name", "-n", "--output-format",
        "--permission-mode", "--permission-prompts", "--plugin-dir", "--plugin-url",
        "--prompt-suggestions", "--remote-control", "--remote-control-session-name-prefix",
        "--resume", "-r", "--session-id", "--setting-sources", "--settings", "--system-prompt",
        "--system-prompt-snapshot", "--teleport", "--tools", "--worktree", "-w",
    ]
    private static let claudeNoninteractiveOptions: Set<String> = [
        "--background", "--bg", "--cloud", "--desktop", "--help", "-h", "--print", "-p",
        "--version", "-v",
    ]
    private static let claudeNoninteractiveCommands: Set<String> = [
        "accept-program", "agents", "auth", "auto-mode", "doctor", "gateway", "import", "install",
        "logs", "mcp", "plugin", "plugins", "purge", "respawn", "rm", "setup-token", "stop", "kill",
        "ultrareview", "update", "upgrade",
    ]
    private static let codexOptionsWithValues: Set<String> = [
        "--config", "-c", "--remote", "--remote-auth-token-env", "--image", "-i", "--model", "-m",
        "--local-provider", "--profile", "-p", "--sandbox", "-s", "--cd", "-C", "--add-dir",
        "--ask-for-approval", "-a",
    ]
    private static let codexNoninteractiveOptions: Set<String> = ["--help", "-h", "--version", "-v"]
    private static let codexNoninteractiveCommands: Set<String> = [
        "agents", "exec", "e", "review", "login", "logout", "mcp", "plugin", "app-server",
        "remote-control", "app", "completion", "update", "doctor", "sandbox", "debug", "apply", "a",
        "queue", "archive", "delete", "migrate-rollouts", "unarchive", "cloud", "exec-server", "features",
        "help",
    ]

    private static let supportedBridgeAgentExecutables: Set<String> = [
        "claude", "claude-code", "codex", "codex-cli", "gemini", "clawed", "clawed-cli", "openclaw",
    ]
}
