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

    /// Shell syntax operates on individual apostrophes, even inside a grapheme cluster.
    static func singleQuotedShellWord(_ value: String) -> String {
        let parts = value.unicodeScalars.split(separator: "'", omittingEmptySubsequences: false)
        return "'" + parts.map(String.init).joined(separator: "'\\''") + "'"
    }

    /// Only remote commands and the launcher's generated shell payload are shell text.
    /// Broker argv is already tokenized; never split or dequote it a second time.
    static func isBridgeEligibleSSHAgentCommand(_ command: String) -> Bool {
        guard let tokens = strictShellTokens(command) else { return false }
        var words = tokens[...]
        while let word = words.first, isEnvironmentAssignment(word) { words.removeFirst() }
        if words.first == "exec" { words.removeFirst() }
        guard let executable = words.popFirst() else { return false }
        return isInteractiveAgent(executable, words)
    }

    static func isBridgeEligibleDirectAgentCommand(_ command: String) -> Bool {
        let launch = AgentChannelController.launchInvocation(for: command)
        return isBridgeEligibleAgentLaunch(command: launch.executable, arguments: launch.args)
    }

    static func isBridgeEligibleAgentLaunch(command: String, arguments: [String]) -> Bool {
        guard !command.utf8.contains(0), !arguments.contains(where: { $0.utf8.contains(0) }) else { return false }
        if let source = AgentChannelController.generatedCommand(executable: command, arguments: arguments) {
            if command == "/bin/zsh", !arguments.isEmpty { return isBridgeEligibleSSHAgentCommand(source) }
            // A one-word profile can bypass the shell. Reject malformed source
            // there too, but still match the literal executable, not parsed tokens.
            guard strictShellTokens(source) != nil else { return false }
        }
        return isInteractiveAgent(command, arguments[...])
    }

    private static func basename(_ word: String) -> String? {
        let scalars = word.unicodeScalars
        guard !word.isEmpty, scalars.first != "-", scalars.last != "/", !scalars.contains("=") else { return nil }
        return scalars.split(separator: "/").last.map(String.init)
    }

    private static func isInteractiveAgent(_ executable: String, _ arguments: ArraySlice<String>) -> Bool {
        var words = arguments
        var name = basename(executable)
        if name == "env" {
            guard parseEnvironmentOptions(&words) else { return false }
            while let word = words.first, isEnvironmentAssignment(word) { words.removeFirst() }
            guard let program = words.popFirst() else { return false }
            name = basename(program)
        }
        switch name {
        case "claude", "claude-code":
            guard let parsed = claudeOptions.parse(words) else { return false }
            return !claudeNoninteractiveCommands.contains(parsed.positionals.first ?? "")
        case "codex", "codex-cli":
            guard let parsed = codexOptions.parse(words) else { return false }
            let args = parsed.positionals
            let trailingCount = parsed.trailingPrompt?.count ?? 0
            if args.first == "resume" || args.first == "fork" {
                return trailingCount <= 1 && args.count + trailingCount <= 3
            }
            if codexNoninteractiveCommands.contains(args.first ?? "") { return false }
            if parsed.trailingPrompt != nil { return trailingCount <= 1 && args.count + trailingCount <= 1 }
            return args.count <= 1 && !codexNoninteractiveCommands.contains(args.first ?? "")
        case "gemini":
            guard let args = geminiOptions.parse(words)?.positionals else { return false }
            return !["mcp", "extension", "extensions", "skills", "skill", "hooks", "hook", "help"].contains(args.first)
        case "openclaw":
            guard let args = openClawOptions.parse(words)?.positionals, args.count <= 2 else { return false }
            return ["tui", "terminal", "chat", "resume", "attach"].contains(args.first)
        case "clawed", "clawed-cli":
            return words.isEmpty || words.elementsEqual(["tui"])
        case "ollama":
            // A prompt after the model makes `run` a one-shot request.
            guard let parsed = ollamaOptions.parse(words) else { return false }
            let args = parsed.positionals + (parsed.trailingPrompt ?? [])
            return args.count == 2 && args[0] == "run" && !args[1].isEmpty
        default:
            return false
        }
    }

    /// env stops parsing options at `--` or the first assignment/utility. A short
    /// option taking an operand consumes the rest of its cluster or the next word.
    private static func parseEnvironmentOptions(_ words: inout ArraySlice<String>) -> Bool {
        while let word = words.first, word.unicodeScalars.first == "-" {
            words.removeFirst()
            if word == "--" || word == "-" { return true }
            if word == "--ignore-environment" || word == "-v" { continue }
            let option: (name: String, value: String?)
            if word.utf8.starts(with: "--".utf8) {
                option = splitOption(word)
            } else {
                let cluster = word.unicodeScalars.dropFirst().drop(while: { $0 == "i" })
                guard let flag = cluster.first else { continue }
                guard flag == "u" || flag == "C" || flag == "P" else { return false }
                option = splitOption("-" + String(cluster))
            }
            guard ["-u", "--unset", "-C", "--chdir", "-P"].contains(option.name),
                  let value = option.value ?? words.popFirst(), !value.isEmpty,
                  value.unicodeScalars.first != "-" else { return false }
            if ["-u", "--unset"].contains(option.name), !isEnvironmentName(value) { return false }
        }
        return true
    }

    /// Split --long=value or -xvalue without swallowing a combining scalar.
    private static func splitOption(_ word: String) -> (name: String, value: String?) {
        let scalars = word.unicodeScalars
        if word.utf8.starts(with: "--".utf8) {
            let parts = scalars.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return (String(parts[0]), parts.count == 2 ? String(parts[1]) : nil)
        }
        let suffix = scalars.dropFirst(2)
        return (String(scalars.prefix(2)), suffix.isEmpty ? nil : String(suffix))
    }

    /// Only known interactive options may consume operands. An unknown option's
    /// arity could hide a subcommand, so never infer it from the following word.
    private struct AgentOptions {
        var flags: Set<String> = []
        var flagsWithAttachedValues: Set<String> = []
        var allowsEmptyAttachedValues: Set<String> = []
        var required: Set<String> = []
        var optional: Set<String> = []
        var variadic: Set<String> = []

        struct Parsed {
            var positionals: [String]
            var trailingPrompt: [String]?
        }

        func parse(_ input: ArraySlice<String>) -> Parsed? {
            var words = input
            var result: [String] = []
            while let word = words.popFirst() {
                if word == "--" { return Parsed(positionals: result, trailingPrompt: Array(words)) }
                guard word.unicodeScalars.first == "-" else {
                    result.append(word)
                    continue
                }
                if flags.contains(word) { continue }
                let (name, value) = splitOption(word)
                if flagsWithAttachedValues.contains(name), let value, !value.isEmpty { continue }
                guard required.contains(name) || optional.contains(name) || variadic.contains(name) else { return nil }
                // Claude's --add-dir=src ends the option, unlike --add-dir src ... .
                if let value {
                    guard !value.isEmpty || allowsEmptyAttachedValues.contains(name) else { return nil }
                    continue
                }
                if let next = words.first, next.unicodeScalars.first != "-" {
                    words.removeFirst()
                } else if !optional.contains(name) {
                    return nil
                }
                if variadic.contains(name) {
                    while let next = words.first, next.unicodeScalars.first != "-" { words.removeFirst() }
                }
            }
            return Parsed(positionals: result, trailingPrompt: nil)
        }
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
                if quote == .double, ![34, 36, 92, 96].contains(scalar.value) { token.append("\\") }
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

    private static let claudeOptions = AgentOptions(
        flags: ["--allow-dangerously-skip-permissions", "--ax-screen-reader", "--bare", "--brief", "--chrome",
                "-c", "--continue", "--dangerously-skip-permissions", "--disable-slash-commands",
                "--exclude-dynamic-system-prompt-sections", "--fork-session", "--ide", "--no-chrome",
                "--restricted", "--safe-mode", "--strict-mcp-config", "--verbose"],
        allowsEmptyAttachedValues: ["--tools"],
        required: ["--agent", "--agents", "--append-system-prompt", "--autocompact", "--debug-file", "--effort",
                   "--fallback-model", "--model", "--name", "-n", "--permission-mode", "--plugin-dir", "--plugin-url",
                   "--remote-control-session-name-prefix", "--session-id", "--setting-sources", "--settings",
                   "--system-prompt", "--system-prompt-snapshot"],
        optional: ["--debug", "-d", "--from-pr", "--prompt-suggestions", "--remote-control", "--resume", "-r",
                   "--teleport", "--worktree", "-w"],
        variadic: ["--add-dir", "--allowedTools", "--allowed-tools", "--betas", "--disallowedTools",
                   "--disallowed-tools", "--file", "--mcp-config", "--tools"]
    )
    private static let claudeNoninteractiveCommands: Set<String> = [
        "accept-program", "agents", "auth", "auto-mode", "doctor", "gateway", "help", "import", "install",
        "logs", "mcp", "plugin", "plugins", "purge", "respawn", "rm", "setup-token", "stop", "kill",
        "ultrareview", "update", "upgrade",
    ]
    private static let codexOptions = AgentOptions(
        flags: ["--strict-config", "--oss", "--approve-for-me", "--dangerously-bypass-approvals-and-sandbox",
                "--dangerously-bypass-hook-trust", "--worktree", "--search", "--no-alt-screen", "--no-daemon",
                "--last", "--all", "--include-non-interactive", "--full-auto"],
        required: ["--config", "-c", "--enable", "--disable", "--remote", "--remote-auth-token-env",
                   "--model", "-m", "--local-provider", "--profile", "-p", "--sandbox", "-s", "--cd", "-C",
                   "--add-dir", "--ask-for-approval", "-a"],
        variadic: ["--image", "-i"]
    )
    private static let codexNoninteractiveCommands: Set<String> = [
        "agents", "exec", "e", "review", "login", "logout", "mcp", "plugin", "app-server",
        "remote-control", "app", "completion", "update", "doctor", "sandbox", "debug", "apply", "a",
        "queue", "archive", "delete", "migrate-rollouts", "unarchive", "cloud", "exec-server", "features",
        "help",
    ]
    private static let geminiOptions = AgentOptions(
        flags: ["-d", "--debug", "-s", "--sandbox", "-y", "--yolo", "--screen-reader", "--raw-output",
                "--accept-raw-output-risk"],
        flagsWithAttachedValues: ["--sandbox"],
        required: ["-m", "--model", "-i", "--prompt-interactive", "--approval-mode", "--policy", "-r", "--resume",
                   "--allowed-mcp-server-names", "--allowed-tools", "-e", "--extensions", "--include-directories"]
    )
    private static let openClawOptions = AgentOptions(
        flags: ["--dev", "--no-color", "--deliver", "--local"],
        required: ["--profile", "--container", "--log-level", "--history-limit", "--message", "--password",
                   "--session", "--thinking", "--timeout-ms", "--tls-fingerprint", "--token", "--url", "--handoff"]
    )
    private static let ollamaOptions = AgentOptions(
        flags: ["--hidethinking", "--insecure", "--nowordwrap", "--think", "--verbose"],
        flagsWithAttachedValues: ["--think", "--verbose"],
        required: ["--format", "--keepalive", "--voice"]
    )
}
