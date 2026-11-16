import XCTest
@testable import Holoscape

final class MCPChannelControllerTests: XCTestCase {

    @MainActor
    func testDisplayLabelWithoutInstance() {
        let controller = MCPChannelController(id: UUID(), endpoint: URL(string: "http://localhost:8080/mcp/ceo")!, label: "CEO", instanceNumber: nil)
        XCTAssertEqual(controller.displayLabel, "CEO")
    }

    @MainActor
    func testDisplayLabelWithInstance() {
        let controller = MCPChannelController(id: UUID(), endpoint: URL(string: "http://localhost:8080/mcp/ceo")!, label: "CEO", instanceNumber: 2)
        XCTAssertEqual(controller.displayLabel, "CEO 2")
    }

    @MainActor
    func testNumberedMCPCustomLabelIsExactPresentationValue() {
        let controller = MCPChannelController(id: UUID(), endpoint: URL(string: "http://localhost:8080/mcp/ceo")!, label: "CEO", instanceNumber: 2)

        controller.setCustomDisplayLabel("Build")

        XCTAssertEqual(controller.displayLabel, "Build")
    }

    @MainActor
    func testChannelTypeIsMCP() {
        let controller = MCPChannelController(id: UUID(), endpoint: URL(string: "http://localhost:8080")!, label: "CEO", instanceNumber: nil)
        XCTAssertEqual(controller.channelType, .mcp)
    }

    @MainActor
    func testInitialStateIsDisconnected() {
        let controller = MCPChannelController(id: UUID(), endpoint: URL(string: "http://localhost:8080")!, label: "CEO", instanceNumber: nil)
        XCTAssertEqual(controller.state, .disconnected)
        XCTAssertNil(controller.activatedAt)
    }

    @MainActor
    func testSendInputGuardsEmptyText() {
        let controller = MCPChannelController(id: UUID(), endpoint: URL(string: "http://localhost:8080")!, label: "CEO", instanceNumber: nil)
        // Should not crash or send when disconnected
        controller.sendInput("")
        controller.sendInput("test")
        XCTAssertEqual(controller.state, .disconnected)
    }

    @MainActor
    func testDeactivateResetsState() {
        let controller = MCPChannelController(id: UUID(), endpoint: URL(string: "http://localhost:8080")!, label: "CEO", instanceNumber: nil)
        controller.deactivate()
        XCTAssertEqual(controller.state, .disconnected)
        XCTAssertNil(controller.activatedAt)
    }

    @MainActor
    func testEndpointAccessible() {
        let url = URL(string: "http://localhost:8080/mcp/ceo")!
        let controller = MCPChannelController(id: UUID(), endpoint: url, label: "CEO", instanceNumber: nil)
        XCTAssertEqual(controller.endpoint, url)
    }

    @MainActor
    func testProfileLabelAccessible() {
        let controller = MCPChannelController(id: UUID(), endpoint: URL(string: "http://localhost:8080")!, label: "Auxesis CEO", instanceNumber: nil)
        XCTAssertEqual(controller.profileLabel, "Auxesis CEO")
    }

    @MainActor
    func testApplyAppearanceRespectsSkinContextOverride() {
        let controller = MCPChannelController(id: UUID(), endpoint: URL(string: "http://localhost:8080")!, label: "MCP", instanceNumber: nil)
        var appearance = AppearanceConfig.default
        appearance.backgroundColor = "#142230"
        appearance.fontFamily = "Menlo"
        appearance.fontSize = 15
        appearance.ansiColors = ["foreground": "#abcdef"]

        controller.applyAppearance(appearance)

        XCTAssertEqual(controller.backgroundColorForTesting, NSColor(hex: "#142230"))
        XCTAssertEqual(controller.textColorForTesting, NSColor(hex: "#abcdef"))
        XCTAssertEqual(controller.fontForTesting?.pointSize, 15)

        let snap = ReactiveUniformSnapshot()
        var surfaces = SkinContext.builtInDefaults(reactive: snap).allResolvedSurfacesForTesting
        let skinBg = NSColor(red: 0.25, green: 0.15, blue: 0.35, alpha: 1.0)
        let skinFg = NSColor(red: 0.95, green: 0.85, blue: 0.75, alpha: 1.0)
        surfaces[.windowBackground] = SkinContext.ResolvedSurface(
            fill: .color(skinBg),
            border: nil,
            corner: .uniform(0),
            padding: .init(),
            shadow: nil,
            font: nil,
            text: .init(color: skinFg, shadow: nil),
            animation: nil,
            states: []
        )
        controller.skinContext = SkinContext(surfaces: surfaces, reactive: snap)

        XCTAssertEqual(controller.backgroundColorForTesting, skinBg)
        XCTAssertEqual(controller.textColorForTesting, skinFg)
        XCTAssertEqual(controller.fontForTesting?.pointSize, 15)
    }
}
