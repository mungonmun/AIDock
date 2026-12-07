import CoreGraphics
import Foundation

public enum DockOrientation: String, Sendable, Equatable {
    case bottom, left, right

    /// The `orientation` value in the `com.apple.dock` domain; bottom if unknown or missing.
    public init(defaultsValue: String?) {
        self = defaultsValue.flatMap(DockOrientation.init(rawValue:)) ?? .bottom
    }
}

public enum PanelGeometry {
    /// The Accessibility API uses the top-left corner of the primary screen as origin, AppKit the bottom-left corner.
    /// The conversion uses the primary screen's height for all screens.
    public static func appKitRect(fromAccessibility rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: rect.origin.x,
            y: primaryScreenHeight - rect.origin.y - rect.height,
            width: rect.width,
            height: rect.height
        )
    }

    /// Places the panel next to the Dock, aligned with the icon, and fits it into the screen's visible area.
    /// All rectangles are in AppKit coordinates.
    public static func panelFrame(
        iconFrame: CGRect,
        panelSize: CGSize,
        orientation: DockOrientation,
        visibleFrame: CGRect,
        gap: CGFloat = 8
    ) -> CGRect {
        var origin: CGPoint
        switch orientation {
        case .bottom:
            origin = CGPoint(
                x: iconFrame.midX - panelSize.width / 2,
                y: max(iconFrame.maxY, visibleFrame.minY) + gap
            )
        case .left:
            origin = CGPoint(
                x: max(iconFrame.maxX, visibleFrame.minX) + gap,
                y: iconFrame.midY - panelSize.height / 2
            )
        case .right:
            origin = CGPoint(
                x: min(iconFrame.minX, visibleFrame.maxX) - gap - panelSize.width,
                y: iconFrame.midY - panelSize.height / 2
            )
        }
        // Fit to the screen on the axis along the Dock; if the panel is larger than the screen, align it to the start.
        switch orientation {
        case .bottom:
            origin.x = clamp(origin.x, visibleFrame.minX + gap, visibleFrame.maxX - gap - panelSize.width)
        case .left, .right:
            origin.y = clamp(origin.y, visibleFrame.minY + gap, visibleFrame.maxY - gap - panelSize.height)
        }
        return CGRect(origin: origin, size: panelSize)
    }

    /// Icon area for hover: the icon frame extended to the screen edge the Dock sits on.
    /// The Dock highlights the item even when the pointer is at the very edge of the screen, so we behave the same.
    public static func iconHitRect(iconFrame: CGRect, orientation: DockOrientation, screenFrame: CGRect) -> CGRect {
        switch orientation {
        case .bottom:
            let minY = min(iconFrame.minY, screenFrame.minY)
            return CGRect(x: iconFrame.minX, y: minY, width: iconFrame.width, height: iconFrame.maxY - minY)
        case .left:
            let minX = min(iconFrame.minX, screenFrame.minX)
            return CGRect(x: minX, y: iconFrame.minY, width: iconFrame.maxX - minX, height: iconFrame.height)
        case .right:
            let maxX = max(iconFrame.maxX, screenFrame.maxX)
            return CGRect(x: iconFrame.minX, y: iconFrame.minY, width: maxX - iconFrame.minX, height: iconFrame.height)
        }
    }

    /// Invisible rectangle that covers the gap between the icon and the panel.
    /// Along the Dock axis it spans both the icon and the panel, so the panel stays open when the pointer moves diagonally.
    public static func bridgeRect(iconFrame: CGRect, panelFrame: CGRect, orientation: DockOrientation) -> CGRect {
        let union = iconFrame.union(panelFrame)
        switch orientation {
        case .bottom:
            let minY = iconFrame.maxY, maxY = panelFrame.minY
            guard maxY > minY else { return .null }
            return CGRect(x: union.minX, y: minY, width: union.width, height: maxY - minY)
        case .left:
            let minX = iconFrame.maxX, maxX = panelFrame.minX
            guard maxX > minX else { return .null }
            return CGRect(x: minX, y: union.minY, width: maxX - minX, height: union.height)
        case .right:
            let minX = panelFrame.maxX, maxX = iconFrame.minX
            guard maxX > minX else { return .null }
            return CGRect(x: minX, y: union.minY, width: maxX - minX, height: union.height)
        }
    }

    private static func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
        high < low ? low : min(max(value, low), high)
    }
}
