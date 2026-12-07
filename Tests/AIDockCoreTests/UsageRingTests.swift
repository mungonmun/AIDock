import CoreGraphics
import Foundation
import Testing
@testable import AIDockCore

@Suite struct UsageRingTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func snapshot(_ fractions: [Double], age: TimeInterval = 0) -> UsageSnapshot {
        UsageSnapshot(providerID: "claude", fetchedAt: now.addingTimeInterval(-age),
                      windows: fractions.map { UsageWindow(label: "w", usedFraction: $0, resetsAt: nil) },
                      planName: nil)
    }

    @Test func showsMostUsedWindow() {
        #expect(UsageRing.display(snapshot: snapshot([0.3, 0.62]), now: now) == .usage(fraction: 0.62, level: .normal))
    }

    @Test func levelsFollowThresholds() {
        #expect(UsageRing.display(snapshot: snapshot([0.85]), now: now) == .usage(fraction: 0.85, level: .warning))
        #expect(UsageRing.display(snapshot: snapshot([0.97]), now: now) == .usage(fraction: 0.97, level: .critical))
    }

    @Test func missingOrStaleDataIsUnavailable() {
        #expect(UsageRing.display(snapshot: nil, now: now) == .unavailable)
        #expect(UsageRing.display(snapshot: snapshot([0.5], age: 31 * 60), now: now) == .unavailable)
        #expect(UsageRing.display(snapshot: snapshot([0.5], age: 29 * 60), now: now) == .usage(fraction: 0.5, level: .normal))
    }

    @Test func nearnessIsMeasuredAcrossTheDockEdge() {
        let frame = CGRect(x: 5, y: 172, width: 47, height: 35)
        // Left Dock: pointer at the edge but far below the icon → still near (the Dock may slide open).
        #expect(UsageRing.isNear(mouse: CGPoint(x: 0, y: 900), frame: frame, orientation: .left))
        #expect(!UsageRing.isNear(mouse: CGPoint(x: 400, y: 180), frame: frame, orientation: .left))
        // Bottom Dock: vertical distance.
        let bottom = CGRect(x: 600, y: 4, width: 48, height: 48)
        #expect(UsageRing.isNear(mouse: CGPoint(x: 10, y: 100), frame: bottom, orientation: .bottom))
        #expect(!UsageRing.isNear(mouse: CGPoint(x: 600, y: 400), frame: bottom, orientation: .bottom))
    }

    @Test func readsEveryStepWhenNearOtherwiseThrottled() {
        let frame = CGRect(x: 5, y: 172, width: 47, height: 35)
        #expect(UsageRing.shouldReadFrame(mouse: CGPoint(x: 20, y: 180), lastKnownFrame: frame,
                                          orientation: .left, secondsSinceLastRead: 0.05))
        #expect(!UsageRing.shouldReadFrame(mouse: CGPoint(x: 800, y: 180), lastKnownFrame: frame,
                                           orientation: .left, secondsSinceLastRead: 0.5))
        #expect(UsageRing.shouldReadFrame(mouse: CGPoint(x: 800, y: 180), lastKnownFrame: frame,
                                          orientation: .left, secondsSinceLastRead: 1.0))
        #expect(!UsageRing.shouldReadFrame(mouse: .zero, lastKnownFrame: nil,
                                           orientation: .left, secondsSinceLastRead: 0.2))
    }

    @Test func ringIsCenteredSquareInItemBox() {
        let rect = UsageRing.ringRect(in: CGRect(x: 5, y: 172, width: 47, height: 35))
        #expect(rect == CGRect(x: 11, y: 172, width: 35, height: 35))
    }
}
