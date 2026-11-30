import XCTest
import AppKit
@testable import Holoscape

/// Task 9.2 — SidebarView + SidebarTabEntry read container, selected-row,
/// and normal-row fills from the injected SkinContext. The four
/// notification-state colors (permission / idle / unread + their text
/// tints) remain hardcoded; state-variant reactive matching for those
/// lands with Task 11.
@MainActor
final class SidebarViewSkinContextTests: XCTestCase {

    private func context(_ overrides: [SurfaceKey: NSColor]) -> SkinContext {
        let snap = ReactiveUniformSnapshot()
        var surfaces = SkinContext.builtInDefaults(reactive: snap).allResolvedSurfacesForTesting
        for (key, color) in overrides {
            surfaces[key] = SkinContext.ResolvedSurface(
                fill: .color(color), border: nil, corner: .uniform(0),
                padding: .init(), shadow: nil, font: nil,
                text: .init(color: color, shadow: nil),
                animation: nil, states: []
            )
        }
        return SkinContext(surfaces: surfaces, reactive: snap)
    }

    // MARK: - SidebarView container

    func testSidebarContainerRepaintsFromSkin() {
        let view = SidebarView(frame: NSRect(x: 0, y: 0, width: 220, height: 400))
        let teal = NSColor(red: 0, green: 0.5, blue: 0.5, alpha: 1)
        view.skinContext = context([.sidebarContainer: teal])
        XCTAssertEqual(view.layer?.backgroundColor, teal.cgColor)
    }

    func testSidebarContainerNilRestoresBuiltIn() {
        let view = SidebarView(frame: NSRect(x: 0, y: 0, width: 220, height: 400))
        view.skinContext = context([.sidebarContainer: .red])
        view.skinContext = nil

        let expected = NSColor(hex: "#121b27")!.cgColor
        guard let actual = view.layer?.backgroundColor,
              let a = actual.components, let e = expected.components else {
            XCTFail("Missing components")
            return
        }
        XCTAssertEqual(a.count, e.count)
        for (ac, ec) in zip(a, e) {
            XCTAssertEqual(ac, ec, accuracy: 0.001)
        }
    }

    // MARK: - SidebarTabEntry selected/normal

    func testTabEntrySelectedFillFromSkin() {
        let entry = SidebarTabEntry(frame: NSRect(x: 0, y: 0, width: 200, height: 36))
        let purple = NSColor(red: 0.5, green: 0, blue: 0.8, alpha: 1)
        entry.skinContext = context([.sidebarRowSelected: purple])
        entry.configure(label: "test", hasUnread: false, state: .active, isActive: true)
        assertCGColorComponents(entry.layer?.backgroundColor, purple.cgColor,
                                reason: "Selected row fill comes from sidebar.row.selected")
    }

    func testTabEntryNormalFillFromSkin() {
        let entry = SidebarTabEntry(frame: NSRect(x: 0, y: 0, width: 200, height: 36))
        let navy = NSColor(red: 0.05, green: 0.05, blue: 0.15, alpha: 1)
        entry.skinContext = context([.sidebarRowNormal: navy])
        entry.configure(label: "test", hasUnread: false, state: .active, isActive: false)
        assertCGColorComponents(entry.layer?.backgroundColor, navy.cgColor,
                                reason: "Non-active, non-notification, non-unread rows use sidebar.row.normal")
    }

    // MARK: - Notification path

    func testSkinDidChangeNotificationRefreshesContainer() {
        // Set a skin, forcibly wipe the layer background, then post
        // .skinDidChange and assert the observer re-resolves the fill.
        // Breaks if the selector is misnamed or the observer isn't wired.
        let view = SidebarView(frame: NSRect(x: 0, y: 0, width: 220, height: 400))
        let gold = NSColor(red: 1, green: 0.84, blue: 0, alpha: 1)
        view.skinContext = context([.sidebarContainer: gold])
        view.layer?.backgroundColor = NSColor.black.cgColor

        NotificationCenter.default.post(name: .skinDidChange, object: nil)
        assertCGColorComponents(view.layer?.backgroundColor, gold.cgColor,
                                reason: "SidebarView observer must re-resolve on .skinDidChange")
    }

    func testSkinDidChangeNotificationReRunsEntryConfigure() {
        let entry = SidebarTabEntry(frame: NSRect(x: 0, y: 0, width: 200, height: 36))
        entry.configure(label: "test", hasUnread: false, state: .active, isActive: true)

        let red = NSColor(red: 1, green: 0, blue: 0, alpha: 1)
        entry.skinContext = context([.sidebarRowSelected: red])
        entry.layer?.backgroundColor = NSColor.clear.cgColor

        NotificationCenter.default.post(name: .skinDidChange, object: nil)
        assertCGColorComponents(entry.layer?.backgroundColor, red.cgColor,
                                reason: "Entry observer must re-run last configure on .skinDidChange")
    }

    // MARK: - Forwarding to existing rows

    func testSidebarSkinSwapPropagatesToExistingEntries() throws {
        let view = SidebarView(frame: NSRect(x: 0, y: 0, width: 220, height: 400))
        let channel = MockChannelController(type: .shell, label: "A", state: .active)
        view.updateTabs(channels: [channel], activeId: channel.channelId)

        // Dig the entry out of the stack view — it's the first
        // arranged subview under the scroll view.
        guard let entry = firstSidebarEntry(in: view) else {
            XCTFail("Expected one SidebarTabEntry after updateTabs")
            return
        }

        let lime = NSColor(red: 0.5, green: 1, blue: 0, alpha: 1)
        view.skinContext = context([.sidebarRowSelected: lime])
        assertCGColorComponents(entry.layer?.backgroundColor, lime.cgColor,
                                reason: "didSet forwarding loop must propagate context to existing rows")
    }

    func testSidebarRowsExposeTypeIdentityAndProjectContext() throws {
        let view = SidebarView(frame: NSRect(x: 0, y: 0, width: 220, height: 400))
        let channel = MockChannelController(type: .agentDirect, label: "Floor Manager", state: .active)
        channel.navigationContextOverride = ChannelNavigationContext(
            typeLabel: "Agent",
            identityLabel: "Codex",
            locationPath: "/Users/test/projects/holoscape-agent"
        )

        view.updateTabs(channels: [channel], activeId: channel.channelId)

        guard let entry = firstSidebarEntry(in: view) else {
            XCTFail("Expected one SidebarTabEntry after updateTabs")
            return
        }

        XCTAssertEqual(entry.detailTextForTesting, "Agent • Codex • holoscape-agent")
        XCTAssertEqual(entry.accessibilityHelp(), "Agent, Codex, /Users/test/projects/holoscape-agent")
    }

    func testDefaultSidebarTypographyIsProportionalAndReadable() throws {
        let entry = SidebarTabEntry(frame: NSRect(x: 0, y: 0, width: 220, height: 54))
        entry.skinContext = SkinContext.builtInDefaults(reactive: ReactiveUniformSnapshot())
        entry.configure(label: "Workspace", hasUnread: false, state: .active, isActive: true)

        let fields = entry.subviews.compactMap { $0 as? NSTextField }
        let label = try XCTUnwrap(fields.first { $0.stringValue == "Workspace" })
        let metadata = try XCTUnwrap(fields.first { $0.stringValue == "Shell" })

        XCTAssertFalse(try XCTUnwrap(label.font).fontDescriptor.symbolicTraits.contains(.monoSpace))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(label.font).pointSize, 13)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(metadata.font).pointSize, 11)
    }

    func testNeedsApprovalKeepsVisibleStatusAndContextAtCompactWidth() throws {
        let entry = SidebarTabEntry(frame: NSRect(x: 0, y: 0, width: 167, height: 48))
        let persistentState = PersistentChannelState(kind: .needsApproval, source: .agentAdapter)
        let context = ChannelNavigationContext(
            typeLabel: "Agent",
            identityLabel: "Codex",
            locationPath: "/Users/test/projects/holoscape-agent"
        )

        entry.configure(
            label: "Codex · HoloScape · main",
            channelType: .agentDirect,
            navigationContext: context,
            hasUnread: false,
            state: .active,
            persistentState: persistentState,
            isActive: true
        )
        entry.layoutSubtreeIfNeeded()

        let textFields = entry.subviews.compactMap { $0 as? NSTextField }
        let approval = try XCTUnwrap(textFields.first { $0.stringValue == "Approval" })
        let metadata = try XCTUnwrap(textFields.first { $0.stringValue == "Agent • Codex • holoscape-agent" })
        let label = try XCTUnwrap(textFields.first { $0.stringValue == "Codex · HoloScape · main" })

        XCTAssertGreaterThanOrEqual(approval.frame.width, approval.intrinsicContentSize.width - 1)
        XCTAssertLessThanOrEqual(approval.frame.maxX, entry.bounds.maxX - 5)
        XCTAssertLessThanOrEqual(label.frame.maxX, approval.frame.minX)
        XCTAssertGreaterThan(metadata.frame.width, 100, "Context should use the full second line instead of yielding to status text")
        XCTAssertEqual(entry.accessibilityLabel(), "Codex · HoloScape · main, approval needed")
        XCTAssertEqual(entry.accessibilityHelp(), "Agent, Codex, /Users/test/projects/holoscape-agent")

        entry.configure(
            label: "Codex · HoloScape · main",
            channelType: .agentDirect,
            navigationContext: context,
            hasUnread: false,
            state: .active,
            persistentState: PersistentChannelState(kind: .running, source: .processLifecycle),
            isActive: false,
            notificationType: "permission_prompt"
        )
        entry.layoutSubtreeIfNeeded()
        XCTAssertEqual(approval.stringValue, "Approval", "Legacy permission prompts must remain explicit when runtime state is non-optional")
        XCTAssertEqual(entry.accessibilityLabel(), "Codex · HoloScape · main, approval needed")

        let longReason = "broker transport failed while restoring the previous session"
        entry.configure(
            label: "Codex · HoloScape · main",
            channelType: .agentDirect,
            navigationContext: context,
            hasUnread: false,
            state: .active,
            persistentState: PersistentChannelState(kind: .error, source: .brokerRegistry, reason: longReason),
            isActive: false,
            notificationType: "permission_prompt"
        )
        entry.layoutSubtreeIfNeeded()
        XCTAssertEqual(approval.stringValue, longReason)
        XCTAssertGreaterThan(label.frame.width, 20, "Unbounded error reasons must not collapse the channel label")
        XCTAssertLessThan(approval.frame.width, approval.intrinsicContentSize.width, "Unbounded status reasons must remain compressible")
        XCTAssertLessThanOrEqual(label.frame.maxX, approval.frame.minX)
        XCTAssertEqual(entry.accessibilityLabel(), "Codex · HoloScape · main")
        XCTAssertEqual(entry.accessibilityValue() as? String, "error: \(longReason)", "Persistent error truth must supersede permission accessibility state")
        XCTAssertNil(entry.layer?.backgroundColor, "Superseded permission state must not leave a fallback approval fill")
        assertCGColorComponents(
            label.textColor?.cgColor,
            NSColor.lightGray.cgColor,
            reason: "Superseded permission state must not leave fallback approval text"
        )

        entry.configure(
            label: "Codex · HoloScape · main",
            channelType: .agentDirect,
            navigationContext: context,
            hasUnread: false,
            state: .stale,
            persistentState: PersistentChannelState(kind: .stale, source: .brokerRegistry, reason: "broker session unavailable"),
            isActive: false
        )
        XCTAssertEqual(entry.accessibilityValue() as? String, "stale: broker session unavailable")
    }

    func testApprovalOutranksStaleInteractionAccessibility() {
        let entry = SidebarTabEntry(frame: NSRect(x: 0, y: 0, width: 220, height: 48))
        entry.skinContext = SkinContext.builtInDefaults(reactive: ReactiveUniformSnapshot())

        entry.configure(
            label: "Codex",
            hasUnread: false,
            state: .active,
            persistentState: PersistentChannelState(kind: .running, source: .processLifecycle),
            isActive: false,
            notificationType: "permission_prompt",
            hasStaleInteraction: true
        )

        XCTAssertEqual(entry.statusTextForTesting, "Approval")
        XCTAssertEqual(entry.accessibilityValue() as? String, "needs-approval")
        XCTAssertEqual(entry.layer?.opacity, 1)
    }

    func testDurableErrorAndStaleOutrankRoutineStaleInteractionPresentation() {
        let entry = SidebarTabEntry(frame: NSRect(x: 0, y: 0, width: 220, height: 48))
        entry.skinContext = SkinContext.builtInDefaults(reactive: ReactiveUniformSnapshot())

        let states: [(PersistentChannelState, ChannelState, String, String)] = [
            (.init(kind: .error, source: .brokerRegistry, reason: "command failed"), .active, "command failed", "error: command failed"),
            (.init(kind: .stale, source: .brokerRegistry, reason: "session missing"), .stale, "session missing", "stale: session missing"),
        ]
        for (persistentState, runtimeState, status, accessibilityValue) in states {
            entry.configure(
                label: "Codex",
                hasUnread: false,
                state: runtimeState,
                persistentState: persistentState,
                isActive: false,
                hasStaleInteraction: true
            )

            XCTAssertEqual(entry.statusTextForTesting, status)
            XCTAssertEqual(entry.accessibilityValue() as? String, accessibilityValue)
            XCTAssertEqual(entry.layer?.opacity, 1)
        }
    }

    func testAcceptedOneToThreeCharacterStateMarkersFitCompactSidebarIndicator() throws {
        let entry = SidebarTabEntry(frame: NSRect(x: 0, y: 0, width: 167, height: 48))
        let snapshot = ReactiveUniformSnapshot()

        for symbol in ["W", "WW", "WWW"] {
            var surfaces = SkinContext.builtInDefaults(reactive: snapshot).allResolvedSurfacesForTesting
            surfaces[.sidebarRowIndicator]?.marker = StateMarkerDescriptor(symbol: symbol)
            surfaces[.sidebarRowIndicator]?.states = []
            entry.skinContext = SkinContext(surfaces: surfaces, reactive: snapshot)

            entry.configure(
                label: "Workspace",
                hasUnread: false,
                state: .active,
                persistentState: PersistentChannelState(kind: .running, source: .processLifecycle),
                isActive: false
            )
            entry.layoutSubtreeIfNeeded()

            let marker = try XCTUnwrap(entry.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == symbol })
            XCTAssertGreaterThanOrEqual(marker.frame.width, marker.intrinsicContentSize.width - 1, symbol)
            XCTAssertLessThanOrEqual(marker.frame.maxX, entry.bounds.maxX, symbol)
        }
    }

    func testRequiredPersistentStatesUpdateMarkerStatusAndAccessibilityLive() {
        let entry = SidebarTabEntry(frame: NSRect(x: 0, y: 0, width: 167, height: 48))
        entry.skinContext = SkinContext.builtInDefaults(reactive: ReactiveUniformSnapshot())

        let states: [(PersistentChannelState, String, String, String)] = [
            (.init(kind: .running, source: .processLifecycle), "▶", "Running", "running"),
            (.init(kind: .needsApproval, source: .agentAdapter), "!", "Approval", "needs-approval"),
            (.init(kind: .error, source: .brokerRegistry, reason: "host failed"), "×", "host failed", "error: host failed"),
            (.init(kind: .stale, source: .brokerRegistry, reason: "session missing"), "◌", "session missing", "stale: session missing"),
        ]

        for (state, marker, status, accessibilityValue) in states {
            entry.configure(
                label: "Workspace",
                hasUnread: false,
                state: state.kind == .stale ? .stale : .active,
                persistentState: state,
                isActive: true
            )
            entry.layoutSubtreeIfNeeded()

            XCTAssertEqual(entry.stateMarkerForTesting, marker, state.kind.rawValue)
            XCTAssertEqual(entry.statusTextForTesting, status, state.kind.rawValue)
            XCTAssertEqual(entry.accessibilityValue() as? String, accessibilityValue, state.kind.rawValue)
            XCTAssertLessThanOrEqual(entry.stateMarkerFrameForTesting.maxX, entry.bounds.maxX)
        }
    }

    // MARK: - Unread regression guard

    /// Unread state flows through a `channelUnread: { $gte: 1 }` state
    /// variant on `sidebarRowNormal`. Providing a skin that overrides
    /// the variant must repaint unread rows.
    func testUnreadStateRespondsToSkinVariant() {
        let entry = SidebarTabEntry(frame: NSRect(x: 0, y: 0, width: 200, height: 36))
        // Build a surface with a skin-defined unread variant.
        let snap = ReactiveUniformSnapshot()
        var surfaces = SkinContext.builtInDefaults(reactive: snap).allResolvedSurfacesForTesting
        let unreadOrange = NSColor(red: 1, green: 0.5, blue: 0, alpha: 1)
        surfaces[.sidebarRowNormal] = SkinContext.ResolvedSurface(
            fill: .color(.clear),
            border: nil, corner: .uniform(0), padding: .init(),
            shadow: nil, font: nil,
            text: .init(color: .lightGray, shadow: nil),
            animation: nil,
            states: [
                StateVariant(
                    name: "unread",
                    match: MatchExpression(conditions: ["channelUnread": .operators(["$gte": 1])]),
                    fill: .color("#ff8000")
                )
            ]
        )
        entry.skinContext = SkinContext(surfaces: surfaces, reactive: snap)
        entry.configure(label: "test", hasUnread: true, state: .active, isActive: false)

        assertCGColorComponentsHex(entry.layer?.backgroundColor, unreadOrange.cgColor,
                                   reason: "Unread row must pick up the skin's unread state variant")
    }

    // MARK: - Recovery guidance regression guards

    func testStaleBrokerRecoveryGuidanceIsVisibleOnSidebarEntry() throws {
        let view = SidebarView(frame: NSRect(x: 0, y: 0, width: 220, height: 400))
        let channel = MockChannelController(type: .shell, label: "Recovered", state: .stale)
        channel.recoveryActionOverride = .retryBrokerHost

        view.updateTabs(channels: [channel], activeId: channel.channelId)

        guard let entry = firstSidebarEntry(in: view) else {
            XCTFail("Expected one SidebarTabEntry after updateTabs")
            return
        }

        XCTAssertEqual(entry.accessibilityValue() as? String, "stale: retry broker")
        XCTAssertTrue(entry.toolTip?.contains("Broker host is unavailable") == true, entry.toolTip ?? "nil")
        XCTAssertTrue(entry.accessibilityHelp()?.contains("will not spawn a replacement") == true, entry.accessibilityHelp() ?? "nil")
    }

    /// #7373 follow-up — a sidebar row that recovered (recreated or reattached
    /// after a relaunch) must stop advertising stale recovery guidance.
    func testRecoveredSidebarEntryClearsStaleRecoveryGuidance() throws {
        let view = SidebarView(frame: NSRect(x: 0, y: 0, width: 220, height: 400))
        let channel = MockChannelController(type: .shell, label: "Recovered", state: .stale)
        channel.recoveryActionOverride = .retryBrokerHost
        view.updateTabs(channels: [channel], activeId: channel.channelId)

        channel.recoveryActionOverride = nil
        channel.activate()
        view.updateTabs(channels: [channel], activeId: channel.channelId)

        guard let entry = firstSidebarEntry(in: view) else {
            XCTFail("Expected one SidebarTabEntry after updateTabs")
            return
        }

        XCTAssertEqual(channel.state, .active)
        XCTAssertFalse(
            entry.toolTip?.contains("Broker host is unavailable") == true,
            "Recovered row must clear stale recovery tooltip: \(entry.toolTip ?? "nil")"
        )
        XCTAssertTrue(
            entry.toolTip?.contains("State: active") == true,
            "Recovered row should show active tooltip state: \(entry.toolTip ?? "nil")"
        )
        XCTAssertEqual(entry.accessibilityHelp(), "Shell")
        XCTAssertFalse(
            entry.accessibilityHelp()?.contains("Broker host is unavailable") == true,
            "Recovered row must clear stale recovery instructions: \(entry.accessibilityHelp() ?? "nil")"
        )
        XCTAssertEqual(entry.accessibilityValue() as? String, "running")
    }

    // MARK: - Helpers

    // MARK: - Notification-state regression guards

    /// Permission-prompt state flows through a
    /// `notificationKind: 2` variant on `sidebarRowNormal`. A skin that
    /// overrides that variant must repaint permission-state rows.
    func testPermissionStateRespondsToSkinVariant() {
        let entry = SidebarTabEntry(frame: NSRect(x: 0, y: 0, width: 200, height: 36))
        let snap = ReactiveUniformSnapshot()
        var surfaces = SkinContext.builtInDefaults(reactive: snap).allResolvedSurfacesForTesting
        let permissionMagenta = NSColor(red: 0.8, green: 0, blue: 0.5, alpha: 1)
        surfaces[.sidebarRowNormal] = SkinContext.ResolvedSurface(
            fill: .color(.clear),
            border: nil, corner: .uniform(0), padding: .init(),
            shadow: nil, font: nil,
            text: .init(color: .lightGray, shadow: nil),
            animation: nil,
            states: [
                StateVariant(
                    name: "permission",
                    match: MatchExpression(conditions: ["notificationKind": .scalar(2)]),
                    fill: .color("#cc0080")
                )
            ]
        )
        entry.skinContext = SkinContext(surfaces: surfaces, reactive: snap)
        entry.configure(label: "test", hasUnread: false, state: .active,
                        isActive: false, notificationType: "permission_prompt")
        assertCGColorComponentsHex(entry.layer?.backgroundColor, permissionMagenta.cgColor,
                                   reason: "Permission row must pick up the skin's notificationKind=2 variant")
    }

    /// Per-entry snapshot isolation — two rows with different
    /// `hasUnread` must resolve to different fills at the same moment.
    /// This is the whole point of Option B; would be impossible with a
    /// shared snapshot.
    func testTwoRowsWithDifferentUnreadResolveIndependently() {
        let quiet = SidebarTabEntry(frame: NSRect(x: 0, y: 0, width: 200, height: 36))
        let loud = SidebarTabEntry(frame: NSRect(x: 0, y: 0, width: 200, height: 36))

        let snap = ReactiveUniformSnapshot()
        var surfaces = SkinContext.builtInDefaults(reactive: snap).allResolvedSurfacesForTesting
        surfaces[.sidebarRowNormal] = SkinContext.ResolvedSurface(
            fill: .color(.clear),
            border: nil, corner: .uniform(0), padding: .init(),
            shadow: nil, font: nil,
            text: .init(color: .lightGray, shadow: nil),
            animation: nil,
            states: [
                StateVariant(
                    name: "unread",
                    match: MatchExpression(conditions: ["channelUnread": .operators(["$gte": 1])]),
                    fill: .color("#ff0000")
                )
            ]
        )
        let ctx = SkinContext(surfaces: surfaces, reactive: snap)
        quiet.skinContext = ctx
        loud.skinContext = ctx

        quiet.configure(label: "quiet", hasUnread: false, state: .active, isActive: false)
        loud.configure(label: "loud", hasUnread: true, state: .active, isActive: false)

        // Quiet resolves to the base `.clear` fill — fully transparent.
        let quietAlpha = quiet.layer?.backgroundColor?.alpha ?? -1
        XCTAssertEqual(quietAlpha, 0, accuracy: 0.001,
                       "Row without unread must resolve to transparent base fill")
        // Loud resolves to the state variant (→ red). Hex-derived so
        // use the relaxed tolerance.
        let red = NSColor(red: 1, green: 0, blue: 0, alpha: 1).cgColor
        assertCGColorComponentsHex(loud.layer?.backgroundColor, red,
                                   reason: "Row with unread must resolve to the unread variant color — independently of its sibling")
    }

    // MARK: - Fallback / skinned-default parity

    /// Guards against drift between `SidebarTabEntry`'s standalone-render
    /// fallback constants and `SkinContext.builtInDefaults`' state
    /// variants. For each (hasUnread, notificationType) combination the
    /// skinned path should paint the same CGColor the standalone path
    /// would — and if a future contributor tweaks one side without the
    /// other, this test fires.
    func testSkinnedDefaultMatchesStandaloneFallback() {
        struct Case {
            let label: String
            let hasUnread: Bool
            let notificationType: String?
            let persistentState: PersistentChannelState?
            let expectedHex: String
        }
        let cases: [Case] = [
            Case(label: "unread", hasUnread: true, notificationType: nil, persistentState: nil, expectedHex: "#203447"),
            Case(label: "idle", hasUnread: false, notificationType: "idle_prompt", persistentState: nil, expectedHex: "#173a35"),
            Case(
                label: "idle-running",
                hasUnread: false,
                notificationType: "idle_prompt",
                persistentState: PersistentChannelState(kind: .running, source: .processLifecycle),
                expectedHex: "#173a35"
            ),
            Case(label: "permission", hasUnread: false, notificationType: "permission_prompt", persistentState: nil, expectedHex: "#4a391f"),
        ]
        for testCase in cases {
            let entry = SidebarTabEntry(frame: NSRect(x: 0, y: 0, width: 200, height: 36))
            entry.skinContext = SkinContext.builtInDefaults(reactive: ReactiveUniformSnapshot())
            entry.configure(label: testCase.label, hasUnread: testCase.hasUnread,
                            state: .active, persistentState: testCase.persistentState,
                            isActive: false,
                            notificationType: testCase.notificationType)
            let expected = NSColor(hex: testCase.expectedHex)?.cgColor ?? .clear
            assertCGColorComponentsHex(entry.layer?.backgroundColor, expected,
                                       reason: "Skinned default for \(testCase.label) must match fallback hex \(testCase.expectedHex)")
        }
    }

    // MARK: - Skin swap re-applies configure

    func testSkinSwapReRunsLastConfigure() {
        let entry = SidebarTabEntry(frame: NSRect(x: 0, y: 0, width: 200, height: 36))
        entry.configure(label: "test", hasUnread: false, state: .active, isActive: true)

        let red = NSColor(red: 1, green: 0, blue: 0, alpha: 1)
        entry.skinContext = context([.sidebarRowSelected: red])
        assertCGColorComponents(entry.layer?.backgroundColor, red.cgColor,
                                reason: "Assigning a skin context must re-run the last configure")
    }

    func testSidebarEntrySurfacesIdentityPrefixHoverPressedGradientAndMenu() throws {
        let view = SidebarView(frame: NSRect(x: 0, y: 0, width: 220, height: 400))
        let channel = MockChannelController(type: .agentDirect, label: "Clawed", state: .active)
        channel.tabIdentityIndicatorOverride = .clawed
        view.updateTabs(channels: [channel], activeId: nil)

        guard let entry = firstSidebarEntry(in: view) else {
            XCTFail("Expected one SidebarTabEntry after updateTabs")
            return
        }

        XCTAssertEqual(entry.labelTextForTesting, "◇ Clawed")
        XCTAssertEqual(entry.accessibilityIdentifier(), "sidebar-Clawed")

        let snap = ReactiveUniformSnapshot()
        var surfaces = SkinContext.builtInDefaults(reactive: snap).allResolvedSurfacesForTesting
        surfaces[.sidebarRowPressed] = SkinContext.ResolvedSurface(
            fill: .gradient(.vertical, [
                GradientStop(offset: 0, color: "#112233"),
                GradientStop(offset: 1, color: "#445566"),
            ]),
            border: nil, corner: .uniform(4), padding: .init(),
            shadow: nil, font: nil,
            text: .init(color: .white, shadow: nil),
            animation: nil, states: []
        )
        entry.skinContext = SkinContext(surfaces: surfaces, reactive: snap)

        entry.reconcileHoverState(pointerInside: true, applicationIsActive: true)
        XCTAssertEqual(entry.rowSurfaceKey(isActive: false, preservesSemanticState: false), .sidebarRowHover)
        XCTAssertEqual(entry.rowSpriteState(isActive: false), .hover)

        entry.setPressedState(true)
        XCTAssertEqual(entry.rowSurfaceKey(isActive: false, preservesSemanticState: false), .sidebarRowPressed)
        XCTAssertEqual(entry.rowSpriteState(isActive: false), .pressed)
        XCTAssertEqual(entry.layer?.sublayers?.contains(where: { $0 is CAGradientLayer }), true)

        entry.setPressedState(false)
        XCTAssertEqual(entry.rowSurfaceKey(isActive: false, preservesSemanticState: false), .sidebarRowHover)
    }

    func testSplitPaneViewRespectsTerminalContainerPaddingSurfaceWithDefaultFallback() {
        let pane = SplitPaneView(paneId: UUID())
        let child = NSView(frame: .zero)
        pane.showContent(child)

        XCTAssertEqual(pane.contentInsetsForTesting.top, 6)
        XCTAssertEqual(pane.contentInsetsForTesting.left, 6)

        let snap = ReactiveUniformSnapshot()
        var surfaces = SkinContext.builtInDefaults(reactive: snap).allResolvedSurfacesForTesting
        surfaces[.terminalContainerPadding] = SkinContext.ResolvedSurface(
            fill: .color(.clear),
            border: nil,
            corner: .uniform(0),
            padding: NSEdgeInsets(top: 10, left: 14, bottom: 12, right: 16),
            shadow: nil,
            font: nil,
            text: .init(color: .white, shadow: nil),
            animation: nil,
            states: []
        )
        pane.skinContext = SkinContext(surfaces: surfaces, reactive: snap)

        XCTAssertEqual(pane.contentInsetsForTesting.top, 10)
        XCTAssertEqual(pane.contentInsetsForTesting.left, 14)
        XCTAssertEqual(pane.contentInsetsForTesting.bottom, 12)
        XCTAssertEqual(pane.contentInsetsForTesting.right, 16)
    }

    func testSidebarUsesFlippedDocumentViewTopAnchoring() {
        let view = SidebarView(frame: NSRect(x: 0, y: 0, width: 220, height: 400))
        let channel = MockChannelController(type: .shell, label: "Top", state: .active)
        view.updateTabs(channels: [channel], activeId: channel.channelId)
        view.layoutSubtreeIfNeeded()

        guard let scroll = view.subviews.compactMap({ $0 as? NSScrollView }).first,
              let document = scroll.documentView,
              let entry = firstSidebarEntry(in: view) else {
            XCTFail("Expected flipped documentView and SidebarTabEntry")
            return
        }

        XCTAssertTrue(document.isFlipped)
        XCTAssertNotNil(document.subviews.first(where: { $0 is NSStackView }))
        let entryFrameInSidebar = entry.convert(entry.bounds, to: view)
        XCTAssertEqual(entryFrameInSidebar.maxY, view.bounds.maxY, accuracy: 0.5)
        XCTAssertGreaterThan(entryFrameInSidebar.minY, 300)
    }

    func testSidebarEntryActivePillUnreadDotAndRichTooltips() throws {
        let entry = SidebarTabEntry(frame: NSRect(x: 0, y: 0, width: 220, height: 54))
        let context = ChannelNavigationContext(
            typeLabel: "Agent",
            identityLabel: "Codex",
            locationPath: "/Users/test/projects/holoscape"
        )

        entry.configure(
            label: "holoscape",
            channelType: .agentDirect,
            tabIdentityIndicator: .codex,
            navigationContext: context,
            hasUnread: false,
            state: .active,
            persistentState: PersistentChannelState(kind: .needsApproval, source: .agentAdapter),
            isActive: true
        )
        entry.layoutSubtreeIfNeeded()

        XCTAssertFalse(entry.leadingPillHiddenForTesting)
        XCTAssertEqual(entry.leadingPillFrameForTesting.width, 3, accuracy: 0.5)
        XCTAssertEqual(entry.leadingPillFrameForTesting.height, 24, accuracy: 0.5)
        XCTAssertEqual(entry.accessibilityIdentifier(), "sidebar-holoscape")
        XCTAssertLessThanOrEqual(entry.leadingPillFrameForTesting.maxX, entry.stateMarkerFrameForTesting.minX)
        let fields = entry.subviews.compactMap { $0 as? NSTextField }
        let label = try XCTUnwrap(fields.first { $0.stringValue.contains("holoscape") })
        let activeLabelMinX = label.frame.minX
        XCTAssertGreaterThanOrEqual(activeLabelMinX, entry.stateMarkerFrameForTesting.maxX)
        XCTAssertTrue(entry.toolTip?.contains("holoscape") == true)
        XCTAssertTrue(entry.toolTip?.contains("Agent • Codex") == true)
        XCTAssertTrue(entry.toolTip?.contains("/Users/test/projects/holoscape") == true)
        XCTAssertTrue(entry.toolTip?.contains("State: awaiting approval") == true)

        entry.configure(
            label: "holoscape",
            channelType: .agentDirect,
            tabIdentityIndicator: .codex,
            navigationContext: context,
            hasUnread: true,
            state: .active,
            persistentState: PersistentChannelState(kind: .ready, source: .processLifecycle),
            isActive: false
        )
        entry.layoutSubtreeIfNeeded()

        XCTAssertFalse(entry.leadingPillHiddenForTesting)
        XCTAssertEqual(entry.leadingPillFrameForTesting.width, 3, accuracy: 0.5)
        XCTAssertEqual(entry.leadingPillFrameForTesting.height, 8, accuracy: 0.5)
        XCTAssertEqual(label.frame.minX, activeLabelMinX, accuracy: 0.5)
        XCTAssertTrue(entry.toolTip?.contains("State: active") == true)

        entry.configure(
            label: "holoscape",
            channelType: .agentDirect,
            tabIdentityIndicator: .codex,
            navigationContext: context,
            hasUnread: false,
            state: .disconnected,
            persistentState: PersistentChannelState(kind: .disconnected, source: .processLifecycle),
            isActive: false
        )
        entry.layoutSubtreeIfNeeded()

        XCTAssertTrue(entry.leadingPillHiddenForTesting)
        XCTAssertEqual(label.frame.minX, activeLabelMinX, accuracy: 0.5)
        XCTAssertTrue(entry.toolTip?.contains("State: disconnected") == true)
    }

    // MARK: - Helpers

    /// Strict equality (0.001). Use when both sides are constructed
    /// from the same NSColor(red:) path so no hex rounding is involved.
    private func assertCGColorComponents(_ actual: CGColor?, _ expected: CGColor,
                                         reason: String,
                                         file: StaticString = #filePath, line: UInt = #line) {
        assertCGColorComponents(actual, expected, accuracy: 0.001, reason: reason, file: file, line: line)
    }

    /// Relaxed tolerance (0.01) for cases where the expected color is
    /// hex-derived; 8-bit hex can't represent arbitrary floating-point
    /// component values exactly (`#80` = 128/255 ≈ 0.502 vs 0.5).
    private func firstSidebarEntry(in view: SidebarView) -> SidebarTabEntry? {
        for subview in view.subviews {
            guard let scroll = subview as? NSScrollView,
                  let document = scroll.documentView else { continue }
            if let stack = document as? NSStackView,
               let entry = stack.arrangedSubviews.first as? SidebarTabEntry {
                return entry
            }
            if let stack = document.subviews.first(where: { $0 is NSStackView }) as? NSStackView,
               let entry = stack.arrangedSubviews.first as? SidebarTabEntry {
                return entry
            }
        }
        return nil
    }

    private func assertCGColorComponentsHex(_ actual: CGColor?, _ expected: CGColor,
                                            reason: String,
                                            file: StaticString = #filePath, line: UInt = #line) {
        assertCGColorComponents(actual, expected, accuracy: 0.01, reason: reason, file: file, line: line)
    }

    private func assertCGColorComponents(_ actual: CGColor?, _ expected: CGColor,
                                         accuracy: CGFloat,
                                         reason: String,
                                         file: StaticString = #filePath, line: UInt = #line) {
        guard let a = actual?.components, let e = expected.components else {
            XCTFail("\(reason): missing components", file: file, line: line)
            return
        }
        XCTAssertEqual(a.count, e.count, reason, file: file, line: line)
        for (ac, ec) in zip(a, e) {
            XCTAssertEqual(ac, ec, accuracy: accuracy, reason, file: file, line: line)
        }
    }
}
