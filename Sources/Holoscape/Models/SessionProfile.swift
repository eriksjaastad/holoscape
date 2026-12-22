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
        if executable == "env", let first = arguments.first {
            return isBridgeEligibleAgentTokens(Array(arguments.dropFirst()), executable: first)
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
        let source = command.isEmpty ? defaultCommand : command
        guard let source, let tokens = strictShellTokens(source), !tokens.isEmpty else { return false }
        var remaining = tokens
        if remaining.first == "exec" { remaining.removeFirst() }
        guard !remaining.isEmpty else { return false }
        if URL(fileURLWithPath: remaining[0]).lastPathComponent.lowercased() == "env" {
            remaining.removeFirst()
            while let first = remaining.first, isEnvironmentAssignment(first) {
                remaining.removeFirst()
            }
        }
        guard let executable = remaining.first else { return false }
        return isBridgeEligibleAgentTokens(Array(remaining.dropFirst()), executable: executable)
    }

    private static func isBridgeEligibleAgentTokens(_ arguments: [String], executable: String) -> Bool {
        guard !executable.isEmpty,
              !executable.hasSuffix("/"),
              !executable.hasPrefix("-"),
              !executable.contains("\0") else { return false }
        let basename = URL(fileURLWithPath: executable).lastPathComponent.lowercased()
        guard supportedBridgeAgentExecutables.contains(basename) else { return false }
        if executable.contains("/"), !executable.hasPrefix("/"), !executable.hasPrefix("~/") {
            return false
        }
        guard !arguments.contains(where: { $0.contains("\0") }) else { return false }
        if basename == "claude", let first = arguments.first?.lowercased(),
           first == "mcp" || first == "--print" || first == "-p" {
            return false
        }
        return true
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
                case 36, 38, 40, 41, 59, 60, 62, 96, 124:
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
        guard let equals = token.firstIndex(of: "="), equals != token.startIndex else { return false }
        let name = token[..<equals]
        let identifierStart = CharacterSet.letters.union(CharacterSet(charactersIn: "_"))
        let identifierBody = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_"))
        guard let first = name.unicodeScalars.first, identifierStart.contains(first) else { return false }
        return name.unicodeScalars.dropFirst().allSatisfy { identifierBody.contains($0) }
    }

    private static let supportedBridgeAgentExecutables: Set<String> = [
        "claude", "claude-code", "codex", "codex-cli", "gemini", "clawed", "clawed-cli", "openclaw",
    ]
}
