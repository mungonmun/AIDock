import CoreGraphics
import Foundation
import Testing
@testable import AIDockCore

private typealias Pointer = HoverStateMachine.Pointer
private let onIcon = Pointer(inIcon: true, inBridgeOrPanel: false)
private let onPanel = Pointer(inIcon: false, inBridgeOrPanel: true)

@Suite struct HoverStateMachineTests {
    @Test func opensAfterDelayOnIcon() {
        var machine = HoverStateMachine(openDelay: 0.2, closeDelay: 0.3)
        machine.update(pointer: onIcon, now: 10.0)
        #expect(machine.state == .waiting(deadline: 10.2))
        #expect(machine.deadline == 10.2)
        #expect(!machine.isPanelVisible)

        machine.update(pointer: onIcon, now: 10.19)
        #expect(machine.state == .waiting(deadline: 10.2))

        machine.update(pointer: onIcon, now: 10.2)
        #expect(machine.state == .open)
        #expect(machine.isPanelVisible)
        #expect(machine.deadline == nil)
    }

    @Test func leavingIconWhileWaitingCancels() {
        var machine = HoverStateMachine()
        machine.update(pointer: onIcon, now: 0)
        machine.update(pointer: .outside, now: 0.1)
        #expect(machine.state == .closed)
        // It does not open even if the deadline passes later.
        machine.update(pointer: .outside, now: 1)
        #expect(machine.state == .closed)
    }

    @Test func reenteringIconRestartsTheDelay() {
        var machine = HoverStateMachine(openDelay: 0.2)
        machine.update(pointer: onIcon, now: 0)
        machine.update(pointer: .outside, now: 0.15)
        machine.update(pointer: onIcon, now: 0.18)
        machine.update(pointer: onIcon, now: 0.25)
        #expect(machine.state == .waiting(deadline: 0.38))
    }

    @Test func staysOpenAcrossBridgeAndPanel() {
        var machine = HoverStateMachine()
        machine.update(pointer: onIcon, now: 0)
        machine.update(pointer: onIcon, now: 0.2)
        machine.update(pointer: onPanel, now: 0.5)
        #expect(machine.state == .open)
        machine.update(pointer: onPanel, now: 60)
        #expect(machine.state == .open)
    }

    @Test func closesAfterDelayOutside() {
        var machine = HoverStateMachine(openDelay: 0.2, closeDelay: 0.3)
        machine.update(pointer: onIcon, now: 0)
        machine.update(pointer: onIcon, now: 0.2)
        machine.update(pointer: .outside, now: 1.0)
        #expect(machine.state == .closing(deadline: 1.3))
        #expect(machine.isPanelVisible)

        machine.update(pointer: .outside, now: 1.29)
        #expect(machine.isPanelVisible)

        machine.update(pointer: .outside, now: 1.3)
        #expect(machine.state == .closed)
    }

    @Test func returningWhileClosingReopens() {
        var machine = HoverStateMachine()
        machine.update(pointer: onIcon, now: 0)
        machine.update(pointer: onIcon, now: 0.2)
        machine.update(pointer: .outside, now: 1.0)
        machine.update(pointer: onPanel, now: 1.2)
        #expect(machine.state == .open)
        // The old close deadline no longer applies.
        machine.update(pointer: onPanel, now: 2.0)
        #expect(machine.state == .open)
    }

    @Test func zeroDelaysTransitionImmediately() {
        var machine = HoverStateMachine(openDelay: 0, closeDelay: 0)
        machine.update(pointer: onIcon, now: 0)
        #expect(machine.state == .open)
        machine.update(pointer: .outside, now: 0)
        #expect(machine.state == .closed)
    }

    @Test func pinIgnoresPointerUntilDismissed() {
        var machine = HoverStateMachine()
        machine.togglePin()
        #expect(machine.state == .pinned)
        #expect(machine.isPanelVisible)
        machine.update(pointer: .outside, now: 100)
        #expect(machine.state == .pinned)

        machine.dismiss()
        #expect(machine.state == .closed)
    }

    @Test func clickPinsOpenPanelAndSecondClickCloses() {
        var machine = HoverStateMachine()
        machine.update(pointer: onIcon, now: 0)
        machine.update(pointer: onIcon, now: 0.2)
        machine.togglePin()
        #expect(machine.state == .pinned)
        machine.togglePin()
        #expect(machine.state == .closed)
    }
}

@Suite struct PanelGeometryTests {
    @Test func orientationFromDefaults() {
        #expect(DockOrientation(defaultsValue: "left") == .left)
        #expect(DockOrientation(defaultsValue: "right") == .right)
        #expect(DockOrientation(defaultsValue: "bottom") == .bottom)
        #expect(DockOrientation(defaultsValue: nil) == .bottom)
        #expect(DockOrientation(defaultsValue: "top") == .bottom)
    }

    @Test func convertsAccessibilityRectOnPrimaryScreen() {
        // 1440x900 screen, left Dock: a 40x40 icon 400 pt below the top.
        let rect = PanelGeometry.appKitRect(
            fromAccessibility: CGRect(x: 6, y: 400, width: 40, height: 40),
            primaryScreenHeight: 900
        )
        #expect(rect == CGRect(x: 6, y: 460, width: 40, height: 40))
    }

    @Test func convertsAccessibilityRectOnSecondaryScreens() {
        // Screen above the primary screen: negative y in Accessibility, above the primary screen in AppKit.
        let above = PanelGeometry.appKitRect(
            fromAccessibility: CGRect(x: 100, y: -500, width: 50, height: 50),
            primaryScreenHeight: 900
        )
        #expect(above == CGRect(x: 100, y: 1350, width: 50, height: 50))

        // Item extending below the taller screen on the right: negative y in AppKit.
        let below = PanelGeometry.appKitRect(
            fromAccessibility: CGRect(x: 1500, y: 1000, width: 50, height: 50),
            primaryScreenHeight: 900
        )
        #expect(below == CGRect(x: 1500, y: -150, width: 50, height: 50))
    }

    private let visibleLeftDock = CGRect(x: 52, y: 0, width: 1388, height: 870)

    @Test func leftDockPlacesPanelBesideIconCentered() {
        let frame = PanelGeometry.panelFrame(
            iconFrame: CGRect(x: 6, y: 460, width: 40, height: 40),
            panelSize: CGSize(width: 400, height: 200),
            orientation: .left,
            visibleFrame: visibleLeftDock
        )
        #expect(frame == CGRect(x: 60, y: 380, width: 400, height: 200))
    }

    @Test func leftDockClampsPanelIntoScreenVertically() {
        let top = PanelGeometry.panelFrame(
            iconFrame: CGRect(x: 6, y: 820, width: 40, height: 40),
            panelSize: CGSize(width: 400, height: 200),
            orientation: .left,
            visibleFrame: visibleLeftDock
        )
        #expect(top.maxY == 862)

        let bottom = PanelGeometry.panelFrame(
            iconFrame: CGRect(x: 6, y: 4, width: 40, height: 40),
            panelSize: CGSize(width: 400, height: 200),
            orientation: .left,
            visibleFrame: visibleLeftDock
        )
        #expect(bottom.minY == 8)
    }

    @Test func bottomDockPlacesPanelAboveIconAndClampsHorizontally() {
        let visible = CGRect(x: 0, y: 70, width: 1440, height: 800)
        let centered = PanelGeometry.panelFrame(
            iconFrame: CGRect(x: 700, y: 5, width: 60, height: 60),
            panelSize: CGSize(width: 400, height: 200),
            orientation: .bottom,
            visibleFrame: visible
        )
        #expect(centered == CGRect(x: 530, y: 78, width: 400, height: 200))

        let nearEdge = PanelGeometry.panelFrame(
            iconFrame: CGRect(x: 10, y: 5, width: 60, height: 60),
            panelSize: CGSize(width: 400, height: 200),
            orientation: .bottom,
            visibleFrame: visible
        )
        #expect(nearEdge.minX == 8)
    }

    @Test func rightDockPlacesPanelLeftOfIcon() {
        let frame = PanelGeometry.panelFrame(
            iconFrame: CGRect(x: 1394, y: 460, width: 40, height: 40),
            panelSize: CGSize(width: 400, height: 200),
            orientation: .right,
            visibleFrame: CGRect(x: 0, y: 0, width: 1388, height: 870)
        )
        #expect(frame == CGRect(x: 980, y: 380, width: 400, height: 200))
    }

    @Test func autoHiddenDockUsesIconEdge() {
        // With auto-hide, the visible frame does not exclude the Dock; the panel starts at the icon's edge.
        let frame = PanelGeometry.panelFrame(
            iconFrame: CGRect(x: 6, y: 460, width: 40, height: 40),
            panelSize: CGSize(width: 400, height: 200),
            orientation: .left,
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 870)
        )
        #expect(frame.minX == 54)
    }

    @Test func iconHitRectExtendsToScreenEdge() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let left = PanelGeometry.iconHitRect(
            iconFrame: CGRect(x: 6, y: 460, width: 40, height: 40), orientation: .left, screenFrame: screen)
        #expect(left == CGRect(x: 0, y: 460, width: 46, height: 40))
        #expect(left.contains(CGPoint(x: 0, y: 470)))

        let right = PanelGeometry.iconHitRect(
            iconFrame: CGRect(x: 1394, y: 460, width: 40, height: 40), orientation: .right, screenFrame: screen)
        #expect(right == CGRect(x: 1394, y: 460, width: 46, height: 40))

        let bottom = PanelGeometry.iconHitRect(
            iconFrame: CGRect(x: 700, y: 5, width: 60, height: 60), orientation: .bottom, screenFrame: screen)
        #expect(bottom == CGRect(x: 700, y: 0, width: 60, height: 65))
    }

    @Test func bridgeCoversGapBetweenIconAndPanel() {
        let icon = CGRect(x: 6, y: 460, width: 40, height: 40)
        let panel = CGRect(x: 60, y: 380, width: 400, height: 200)
        let bridge = PanelGeometry.bridgeRect(iconFrame: icon, panelFrame: panel, orientation: .left)
        #expect(bridge == CGRect(x: 46, y: 380, width: 14, height: 200))
        // Straight and diagonal moves from the icon to the panel stay inside the bridge.
        #expect(bridge.contains(CGPoint(x: 53, y: 480)))
        #expect(bridge.contains(CGPoint(x: 55, y: 400)))

        let bottom = PanelGeometry.bridgeRect(
            iconFrame: CGRect(x: 700, y: 5, width: 60, height: 60),
            panelFrame: CGRect(x: 530, y: 78, width: 400, height: 200),
            orientation: .bottom
        )
        #expect(bottom == CGRect(x: 530, y: 65, width: 400, height: 13))

        let touching = PanelGeometry.bridgeRect(
            iconFrame: icon,
            panelFrame: CGRect(x: 46, y: 380, width: 400, height: 200),
            orientation: .left
        )
        #expect(touching.isNull)
    }
}

@Suite struct UsageTextTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    @Test(arguments: [
        (0.0, "now"), (-50.0, "now"), (30.0, "1m"), (720.0, "12m"), (3600.0, "1h"),
        (7500.0, "2h 5m"), (86400.0, "1d"), (273_600.0, "3d 4h"),
    ])
    func timeUntilReset(seconds: Double, expected: String) {
        #expect(UsageText.timeUntilReset(now.addingTimeInterval(seconds), now: now) == expected)
    }

    @Test func stalenessAppearsAfterOneMinute() {
        #expect(UsageText.staleness(fetchedAt: now.addingTimeInterval(-59), now: now) == nil)
        #expect(UsageText.staleness(fetchedAt: now.addingTimeInterval(-60), now: now) == "1m ago")
        #expect(UsageText.staleness(fetchedAt: now.addingTimeInterval(-605), now: now) == "10m ago")
    }

    @Test func accessibilityLabelReadsNameAndUsage() {
        let windows = [
            UsageWindow(label: "Session", usedFraction: 0.62, resetsAt: nil),
            UsageWindow(label: "Weekly", usedFraction: 0.40, resetsAt: nil),
        ]
        #expect(UsageText.accessibilityLabel(appName: "Claude", windows: windows, isRunning: false)
            == "Claude, session 62 percent, weekly 40 percent")
        #expect(UsageText.accessibilityLabel(appName: "Claude", windows: windows, isRunning: true)
            == "Claude, session 62 percent, weekly 40 percent, running")
        #expect(UsageText.accessibilityLabel(appName: "Gemini", windows: [], isRunning: false) == "Gemini")
        #expect(UsageText.accessibilityLabel(appName: "ChatGPT", windows: [], isRunning: false, isInstalled: false)
            == "ChatGPT, not installed")
    }

    @Test func percentClampsAndRounds() {
        #expect(UsageText.percent(0.625) == 63)
        #expect(UsageText.percent(1.4) == 100)
        #expect(UsageText.percent(-1) == 0)
    }
}

@Suite struct CalloutGeometryTests {
    @Test func arrowCentersOnIconAndClampsToCorners() {
        let panel = CGRect(x: 100, y: 80, width: 300, height: 200)
        // Bottom Dock: arrow on the bottom edge, at the icon's x center.
        let bottom = CalloutGeometry.arrowPlacement(iconFrame: CGRect(x: 226, y: 0, width: 48, height: 48),
                                                    panelFrame: panel, orientation: .bottom)
        #expect(bottom == ArrowPlacement(edge: .bottom, offset: 150))
        // Icon beyond the panel's left side: clamped to corner radius + half the arrow width.
        let clamped = CalloutGeometry.arrowPlacement(iconFrame: CGRect(x: 0, y: 0, width: 48, height: 48),
                                                     panelFrame: panel, orientation: .bottom)
        #expect(clamped.offset == CalloutGeometry.cornerRadius + CalloutGeometry.arrowWidth / 2)
        // Left Dock: arrow on the left edge, at the icon's y center (from the panel's bottom).
        let left = CalloutGeometry.arrowPlacement(iconFrame: CGRect(x: 0, y: 150, width: 48, height: 48),
                                                  panelFrame: panel, orientation: .left)
        #expect(left == ArrowPlacement(edge: .left, offset: 94))
    }

    @Test func windowSizeAndBodyLeaveRoomForArrow() {
        let content = CGSize(width: 300, height: 200)
        #expect(CalloutGeometry.windowSize(content: content, orientation: .bottom) == CGSize(width: 300, height: 209))
        #expect(CalloutGeometry.windowSize(content: content, orientation: .left) == CGSize(width: 309, height: 200))
        let bounds = CGRect(x: 0, y: 0, width: 309, height: 200)
        #expect(CalloutGeometry.bodyRect(in: bounds, edge: .left) == CGRect(x: 9, y: 0, width: 300, height: 200))
        #expect(CalloutGeometry.bodyRect(in: bounds, edge: .right) == CGRect(x: 0, y: 0, width: 300, height: 200))
    }

    @Test func pathTipTouchesWindowEdge() {
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 209)
        let path = CalloutGeometry.path(in: bounds, placement: ArrowPlacement(edge: .bottom, offset: 150))
        #expect(path.contains(CGPoint(x: 150, y: 1)))      // near the arrow tip
        #expect(!path.contains(CGPoint(x: 40, y: 3)))      // outside the arrow, below the body
        #expect(path.contains(CGPoint(x: 150, y: 100)))    // body
        #expect(path.boundingBox.minY == 0)
    }

    @Test func pinKeepsPanelOpen() {
        var machine = HoverStateMachine()
        machine.pin()
        machine.update(pointer: .outside, now: 100)
        #expect(machine.state == .pinned)
    }
}

@Suite struct PanelLayoutTests {
    @Test func pagingAndColumns() {
        #expect(PanelLayout.grid.pageCount(for: 0) == 1)
        #expect(PanelLayout.grid.pageCount(for: 15) == 1)
        #expect(PanelLayout.grid.pageCount(for: 16) == 2)
        #expect(PanelLayout.grid.range(page: 1, count: 20) == 15..<20)
        #expect(PanelLayout.grid.range(page: 9, count: 20) == 15..<20)
        #expect(PanelLayout.list.columns(for: 20) == 1)
        #expect(PanelLayout.large.columns(for: 3) == 3)
        #expect(PanelLayout.grid.columns(for: 7) == 4)
        #expect(PanelLayout.grid.columns(for: 30) == 5)
    }

    @Test func oldGroupsDecodeWithoutLayout() throws {
        let json = #"{"id":"11111111-1111-1111-1111-111111111111","name":"A","symbol":"x","items":[]}"#
        let group = try JSONDecoder().decode(DockGroup.self, from: Data(json.utf8))
        #expect(group.layout == nil)
        #expect(group.effectiveLayout == .grid)
    }
}
