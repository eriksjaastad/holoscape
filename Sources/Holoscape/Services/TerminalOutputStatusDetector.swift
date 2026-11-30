import Foundation

/// Detects durable agent/channel state from visible terminal scrollback.
///
/// This intentionally stays small and conservative: it recognizes the
/// Claude Code, Clawed, and Codex approval menus Erik actually needs highlighted,
/// while avoiding classifying arbitrary numbered lists as operator-blocking prompts.
struct TerminalOutputStatusDetector {
    private struct ApprovalPattern {
        let reason: String
        let markers: [String]
        let phrases: [String]
    }

    private static let codexPattern = ApprovalPattern(
        reason: "Codex awaiting approval",
        markers: ["codex"],
        phrases: [
            "allow command",
            "allow this command",
            "allow this action",
            "approve command",
            "requires approval",
            "awaiting approval"
        ]
    )

    private static let clawedPattern = ApprovalPattern(
        reason: "Clawed awaiting approval",
        markers: ["clawed", "openclaw", "open-claw", "open_claw"],
        phrases: [
            "do you want to proceed",
            "do you want to allow",
            "allow command",
            "allow this command",
            "allow this action",
            "approve",
            "permission",
            "requires approval",
            "requires your approval",
            "awaiting approval",
            "waiting for approval"
        ]
    )

    private static let claudePattern = ApprovalPattern(
        reason: "Claude Code awaiting approval",
        markers: [],
        phrases: [
            "do you want to proceed",
            "do you want to allow",
            "allow this command",
            "allow this action",
            "approve",
            "permission",
            "requires your approval",
            "waiting for approval"
        ]
    )

    static func persistentState(fromLastLines lines: [String], now: Date = Date()) -> PersistentChannelState? {
        let normalized = normalizedVisibleOutput(lines)
        guard hasNumberedYesNoChoices(normalized) else { return nil }

        for pattern in [codexPattern, clawedPattern, claudePattern] {
            if matches(pattern, in: normalized) {
                return PersistentChannelState(
                    kind: .needsApproval,
                    source: .terminalOutput,
                    updatedAt: now,
                    reason: pattern.reason
                )
            }
        }

        return nil
    }

    static func containsClaudeApprovalPrompt(_ lines: [String]) -> Bool {
        matches(claudePattern, in: lines)
    }

    static func containsClawedApprovalPrompt(_ lines: [String]) -> Bool {
        matches(clawedPattern, in: lines)
    }

    static func containsCodexApprovalPrompt(_ lines: [String]) -> Bool {
        matches(codexPattern, in: lines)
    }

    private static func matches(_ pattern: ApprovalPattern, in lines: [String]) -> Bool {
        let normalized = normalizedVisibleOutput(lines)
        guard hasNumberedYesNoChoices(normalized) else { return false }
        return matches(pattern, in: normalized)
    }

    private static func matches(_ pattern: ApprovalPattern, in normalized: String) -> Bool {
        let matchesMarker = pattern.markers.isEmpty || pattern.markers.contains { normalized.contains($0) }
        guard matchesMarker else { return false }
        return pattern.phrases.contains { normalized.contains($0) }
    }

    private static func normalizedVisibleOutput(_ lines: [String]) -> String {
        lines
            .suffix(40)
            .joined(separator: "\n")
            .folding(options: [.diacriticInsensitive, .widthInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "—", with: "-")
    }

    private static func hasNumberedYesNoChoices(_ normalized: String) -> Bool {
        guard normalized.contains("1.") || normalized.contains("1)") else { return false }
        guard normalized.contains("yes") && normalized.contains("no") else { return false }

        return (normalized.contains("1. yes") || normalized.contains("1) yes")) &&
            (normalized.contains("2. yes") || normalized.contains("2) yes") || normalized.contains("yes, and") || normalized.contains("yes and")) &&
            (normalized.contains("3. no") || normalized.contains("3) no"))
    }
}
