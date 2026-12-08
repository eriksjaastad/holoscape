import Foundation

/// The window frame persisted in the user config without coupling the model to AppKit.
struct PersistedWindowFrame: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    init(rect: CGRect) {
        self.init(
            x: Double(rect.origin.x),
            y: Double(rect.origin.y),
            width: Double(rect.size.width),
            height: Double(rect.size.height)
        )
    }

    var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

/// Pure geometry policy for restoring a saved main-window frame.
struct WindowGeometry {
    static func restoredFrame(
        persisted: PersistedWindowFrame?,
        visibleFrame: CGRect,
        defaultFrame: CGRect
    ) -> CGRect {
        guard isUsable(defaultFrame), isUsable(visibleFrame), let persisted else {
            return defaultFrame
        }

        let restored = persisted.cgRect
        guard isUsable(restored),
              restored.intersects(visibleFrame),
              restored.width <= visibleFrame.width,
              restored.height <= visibleFrame.height
        else {
            return defaultFrame
        }

        let x = min(max(restored.minX, visibleFrame.minX), visibleFrame.maxX - restored.width)
        let y = min(max(restored.minY, visibleFrame.minY), visibleFrame.maxY - restored.height)
        return CGRect(x: x, y: y, width: restored.width, height: restored.height)
    }

    private static func isUsable(_ rect: CGRect) -> Bool {
        rect.width.isFinite && rect.height.isFinite
            && rect.minX.isFinite && rect.minY.isFinite
            && rect.maxX.isFinite && rect.maxY.isFinite
            && rect.width > 0 && rect.height > 0
    }
}

struct HoloscapeConfig: Codable, Equatable, Sendable {
    var appearance: AppearanceConfig
    var channels: [ChannelMetadata]
    var lastLaunchTimestamp: Date?
    /// The last main-window frame, absent on first launch and in older configs.
    var windowFrame: PersistedWindowFrame? = nil
    /// Highest instance ordinal ever assigned per normalized launch label.
    /// Optional so configurations written before durable numbering still decode.
    var channelInstanceHighWaterMarks: [String: Int]? = nil

    // V1.5 fields — all Optional for backward compatibility with V1 configs
    var sessionProfiles: [SessionProfile]?
    var sshDefaults: SSHDefaults?
    var projectDiscovery: ProjectDiscoveryConfig?
    var sidebarExpanded: Bool?
    var recentSessions: [RecentSession]?

    /// Minutes of no user interaction before a tab gets the stale-interaction badge.
    /// Optional for backward compatibility; nil resolves to 45 minutes.
    var tabStaleThresholdMinutes: Double?

    // V3 fields
    var notifications: NotificationConfig?
    var splitLayout: SplitLayoutConfig?

    // Chrome skinning fields (optional for backward compat)
    var chromeRegions: ChromeRegionState?

    // Plugin settings are optional so core config remains backward-compatible
    // and Holoscape can start as a standalone terminal without any external
    // integration configured.
    var plugins: PluginSettingsConfig?

    static let `default` = HoloscapeConfig(
        appearance: AppearanceConfig.default,
        channels: [],
        lastLaunchTimestamp: nil,
        sessionProfiles: nil,
        sshDefaults: nil,
        projectDiscovery: nil,
        sidebarExpanded: nil,
        recentSessions: nil
    )
}

struct PluginSettingsConfig: Codable, Equatable, Sendable {
    var projectTracker: ProjectTrackerPluginSettingsConfig?
}

struct ProjectTrackerPluginSettingsConfig: Codable, Equatable, Sendable {
    var enabled: Bool?
    var endpoint: String?
    var healthPath: String?
}

extension HoloscapeConfig {
    func projectTrackerPluginConfiguration() -> ProjectTrackerPluginConfiguration {
        guard let settings = plugins?.projectTracker else {
            return .default
        }
        return ProjectTrackerPluginConfiguration(
            enabled: settings.enabled ?? ProjectTrackerPluginConfiguration.default.enabled,
            endpoint: settings.endpoint ?? ProjectTrackerPluginConfiguration.default.endpoint,
            healthPath: settings.healthPath ?? ProjectTrackerPluginConfiguration.default.healthPath
        )
    }
}

struct AppearanceConfig: Codable, Equatable, Sendable {
    var backgroundColor: String
    var transparency: Double
    var fontFamily: String
    var fontSize: Double
    var ansiColors: [String: String]?
    var themeName: String?
    var themeOverrides: [String: String]?
    var skinName: String?
    var customShaderPath: String?

    static let `default` = AppearanceConfig(
        backgroundColor: "#10151d",
        transparency: 1.0,
        fontFamily: "SF Mono",
        fontSize: 13.0,
        ansiColors: nil
    )
}

/// Runtime state for the four collapsible chrome regions plus the
/// active density mode. Persisted in HoloscapeConfig so the layout
/// survives across app launches. Optional on the outer config for
/// backward compatibility with pre-skinning persisted state.
struct ChromeRegionState: Codable, Equatable, Sendable {
    var topCollapsed: Bool
    var rightCollapsed: Bool
    var bottomCollapsed: Bool
    var leftCollapsed: Bool
    /// One of "full", "minimal", "off". Defaults to "full" when absent.
    var densityMode: String?

    static let `default` = ChromeRegionState(
        topCollapsed: false,
        rightCollapsed: false,
        bottomCollapsed: false,
        leftCollapsed: false,
        densityMode: "full"
    )
}
