import CoreGraphics
import Foundation

/// State of the usage ring drawn on top of another app's Dock icon.
public enum UsageRingDisplay: Sendable, Equatable {
    /// Used fraction and warning level of the fullest window.
    case usage(fraction: Double, level: UsageLevel)
    /// No data, session expired or data too old: gray ring.
    case unavailable
}

public enum UsageRing {
    /// Data older than this is not shown (gray ring): an old percentage would be misleading.
    public static let maxSnapshotAge: TimeInterval = 30 * 60
    /// claude.ai is requested at most this often (even if the refresh interval in Settings is shorter).
    public static let minimumFetchInterval: TimeInterval = 180
    /// When the pointer is this close to the Dock strip, the frame is read on every tick (magnification and slide animation).
    public static let nearDistance: CGFloat = 150
    /// When the pointer is far away, the frame is read at most this often.
    public static let farReadInterval: TimeInterval = 1

    public static func display(
        snapshot: UsageSnapshot?,
        now: Date,
        warningThreshold: Double = AppSettings.Defaults.warningThreshold,
        criticalThreshold: Double = AppSettings.Defaults.criticalThreshold
    ) -> UsageRingDisplay {
        guard let snapshot, now.timeIntervalSince(snapshot.fetchedAt) <= maxSnapshotAge else { return .unavailable }
        let state = TileState.make(snapshots: [snapshot], warningThreshold: warningThreshold,
                                   criticalThreshold: criticalThreshold)
        guard let used = state.usedFraction else { return .unavailable }
        return .usage(fraction: used, level: state.level)
    }

    /// Is the pointer close to the icon's strip of the Dock? The strip is measured perpendicular to the Dock edge:
    /// horizontal distance for a left/right Dock, vertical for a bottom Dock. So a pointer moving to the edge counts as near even when the Dock is hidden.
    public static func isNear(mouse: CGPoint, frame: CGRect, orientation: DockOrientation,
                              distance: CGFloat = nearDistance) -> Bool {
        switch orientation {
        case .left, .right: mouse.x >= frame.minX - distance && mouse.x <= frame.maxX + distance
        case .bottom: mouse.y >= frame.minY - distance && mouse.y <= frame.maxY + distance
        }
    }

    /// Should the frame be read on this tick? Every tick when near, once per `farReadInterval` when far.
    /// If no frame is known yet, the pointer counts as far.
    public static func shouldReadFrame(mouse: CGPoint, lastKnownFrame: CGRect?, orientation: DockOrientation,
                                       secondsSinceLastRead: TimeInterval) -> Bool {
        if let frame = lastKnownFrame, isNear(mouse: mouse, frame: frame, orientation: orientation) { return true }
        return secondsSinceLastRead >= farReadInterval
    }

    /// The ring's square inside the icon: the AX item box can be wider than the icon (47×35 in a left Dock).
    public static func ringRect(in itemFrame: CGRect) -> CGRect {
        let side = min(itemFrame.width, itemFrame.height)
        return CGRect(x: itemFrame.midX - side / 2, y: itemFrame.midY - side / 2, width: side, height: side)
    }
}
