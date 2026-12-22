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

    /// Bridge input is terminal text, so SSH is eligible only when its profile
    /// launches the interactive Claude executable directly. Any shell syntax,
    /// arguments, prompt, or subcommand is excluded rather than guessed safe.
    static func isBridgeEligibleSSHAgentCommand(_ command: String) -> Bool {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(where: { $0.isWhitespace }),
              trimmed.unicodeScalars.allSatisfy({ bridgeExecutablePathCharacters.contains($0) }) else {
            return false
        }

        let expanded = (trimmed as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded).lastPathComponent == "claude"
    }

    static func isBridgeEligibleDirectAgentCommand(_ command: String) -> Bool {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.unicodeScalars.contains(where: { shellControlCharacters.contains($0) }) else {
            return false
        }

        var words = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if words.first == "exec" { words.removeFirst() }
        if words.first.map({ URL(fileURLWithPath: $0).lastPathComponent }) == "env" {
            words.removeFirst()
            while let first = words.first,
                  first.hasPrefix("-") || first.contains("=") {
                words.removeFirst()
            }
        }
        guard let executable = words.first else { return false }
        if executable.lowercased().contains("$shell") { return false }
        return !knownShellExecutables.contains(URL(fileURLWithPath: executable).lastPathComponent.lowercased())
    }

    private static let bridgeExecutablePathCharacters = CharacterSet.alphanumerics.union(
        CharacterSet(charactersIn: "/._-+@~")
    )
    private static let shellControlCharacters = CharacterSet(charactersIn: ";|&<>`\n\r")
    private static let knownShellExecutables: Set<String> = [
        "sh", "bash", "zsh", "fish", "dash", "ksh", "csh", "tcsh",
    ]
}
