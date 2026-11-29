import AppKit
import XCTest
@testable import Holoscape

final class HoloscapeTerminalViewTests: XCTestCase {
    @MainActor
    func testApplyAppearanceUpdatesFontColorsAndPalette() {
        let terminalView = HoloscapeTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        let config = AppearanceConfig(
            backgroundColor: "#112233",
            transparency: 1.0,
            fontFamily: "Menlo",
            fontSize: 16,
            ansiColors: ["foreground": "#f0e6d2", "red": "#ff2244"],
            themeName: "Dracula",
            themeOverrides: nil,
            skinName: nil,
            customShaderPath: nil
        )

        terminalView.applyAppearance(config)

        XCTAssertEqual(terminalView.font.pointSize, 16)
        XCTAssertEqual(terminalView.font.familyName, "Menlo")
        XCTAssertEqual(terminalView.nativeBackgroundColor, NSColor(hex: "#112233"))
        XCTAssertEqual(terminalView.nativeForegroundColor, NSColor(hex: "#f0e6d2"))
        XCTAssertEqual(terminalView.installedAnsiColorsForTesting.count, 16)
        XCTAssertEqual(terminalView.installedAnsiColorsForTesting[1], NSColor(hex: "#ff2244"))

        terminalView.applyAppearance(.default)

        XCTAssertEqual(terminalView.font.pointSize, CGFloat(AppearanceConfig.default.fontSize))
        XCTAssertEqual(terminalView.nativeBackgroundColor, NSColor(hex: AppearanceConfig.default.backgroundColor))
        XCTAssertEqual(terminalView.nativeForegroundColor, NSColor(hex: ColorTheme.dark.foreground))
        XCTAssertEqual(terminalView.installedAnsiColorsForTesting.count, 16)
        XCTAssertEqual(terminalView.installedAnsiColorsForTesting[1], NSColor(hex: ColorTheme.dark.ansiColors[1]))
    }

    @MainActor
    func testSSHControllerAppliesAppearanceToTerminalView() {
        let sshProfile = SessionProfile(
            label: "Prod",
            connection: .ssh,
            command: "ssh",
            directory: "/tmp",
            host: "example.com",
            user: "erik"
        )
        let ssh = SSHChannelController(id: UUID(), profile: sshProfile, instanceNumber: nil)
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

        ssh.applyAppearance(config)

        let sshTerm = ssh.contentView as? HoloscapeTerminalView
        XCTAssertEqual(sshTerm?.nativeBackgroundColor, NSColor(hex: "#16202a"))
        XCTAssertEqual(sshTerm?.nativeForegroundColor, NSColor(hex: "#d8e4f0"))
        XCTAssertEqual(sshTerm?.font.pointSize, 16)
    }
}
