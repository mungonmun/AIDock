import CoreGraphics
import Foundation

/// Position of the panel's arrow pointing at the Dock icon. The edge is determined by the Dock orientation.
public struct ArrowPlacement: Equatable, Sendable {
    public enum Edge: Sendable, Equatable { case bottom, left, right }

    public let edge: Edge
    /// Position of the arrow tip along the edge, from the panel's left corner (bottom edge) or bottom corner (side edges).
    public let offset: CGFloat

    public init(edge: Edge, offset: CGFloat) {
        self.edge = edge
        self.offset = offset
    }
}

/// Measurements and shape of the arrowed panel ("callout"). All coordinates are AppKit (y up).
public enum CalloutGeometry {
    public static let arrowDepth: CGFloat = 9
    public static let arrowWidth: CGFloat = 20
    public static let cornerRadius: CGFloat = 16

    public static func edge(for orientation: DockOrientation) -> ArrowPlacement.Edge {
        switch orientation {
        case .bottom: .bottom
        case .left: .left
        case .right: .right
        }
    }

    /// Window size: the content size plus the arrow depth.
    public static func windowSize(content: CGSize, orientation: DockOrientation) -> CGSize {
        switch orientation {
        case .bottom: CGSize(width: content.width, height: content.height + arrowDepth)
        case .left, .right: CGSize(width: content.width + arrowDepth, height: content.height)
        }
    }

    /// Aligns the arrow tip with the icon's center; clamps it so it does not run into the corner rounding.
    public static func arrowPlacement(iconFrame: CGRect, panelFrame: CGRect, orientation: DockOrientation) -> ArrowPlacement {
        let edge = edge(for: orientation)
        let margin = cornerRadius + arrowWidth / 2
        switch edge {
        case .bottom:
            let offset = clamp(iconFrame.midX - panelFrame.minX, margin, panelFrame.width - margin)
            return ArrowPlacement(edge: edge, offset: offset)
        case .left, .right:
            let offset = clamp(iconFrame.midY - panelFrame.minY, margin, panelFrame.height - margin)
            return ArrowPlacement(edge: edge, offset: offset)
        }
    }

    /// Rectangle of the content inside the window (with the arrow side left free).
    public static func bodyRect(in bounds: CGRect, edge: ArrowPlacement.Edge) -> CGRect {
        switch edge {
        case .bottom: CGRect(x: bounds.minX, y: bounds.minY + arrowDepth, width: bounds.width, height: bounds.height - arrowDepth)
        case .left: CGRect(x: bounds.minX + arrowDepth, y: bounds.minY, width: bounds.width - arrowDepth, height: bounds.height)
        case .right: CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width - arrowDepth, height: bounds.height)
        }
    }

    /// Rounded body + arrow as a single path (for masking).
    public static func path(in bounds: CGRect, placement: ArrowPlacement) -> CGPath {
        let body = bodyRect(in: bounds, edge: placement.edge)
        let r = min(cornerRadius, body.width / 2, body.height / 2)
        let half = arrowWidth / 2
        let tl = CGPoint(x: body.minX, y: body.maxY), bl = CGPoint(x: body.minX, y: body.minY)
        let br = CGPoint(x: body.maxX, y: body.minY), tr = CGPoint(x: body.maxX, y: body.maxY)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: body.midX, y: body.maxY))
        path.addArc(tangent1End: tl, tangent2End: bl, radius: r)
        if placement.edge == .left {
            let y = bounds.minY + placement.offset
            path.addLine(to: CGPoint(x: body.minX, y: y + half))
            path.addLine(to: CGPoint(x: bounds.minX, y: y))
            path.addLine(to: CGPoint(x: body.minX, y: y - half))
        }
        path.addArc(tangent1End: bl, tangent2End: br, radius: r)
        if placement.edge == .bottom {
            let x = bounds.minX + placement.offset
            path.addLine(to: CGPoint(x: x - half, y: body.minY))
            path.addLine(to: CGPoint(x: x, y: bounds.minY))
            path.addLine(to: CGPoint(x: x + half, y: body.minY))
        }
        path.addArc(tangent1End: br, tangent2End: tr, radius: r)
        if placement.edge == .right {
            let y = bounds.minY + placement.offset
            path.addLine(to: CGPoint(x: body.maxX, y: y - half))
            path.addLine(to: CGPoint(x: bounds.maxX, y: y))
            path.addLine(to: CGPoint(x: body.maxX, y: y + half))
        }
        path.addArc(tangent1End: tr, tangent2End: tl, radius: r)
        path.closeSubpath()
        return path
    }

    private static func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
        high < low ? (low + high) / 2 : min(max(value, low), high)
    }
}

/// Layout of the panel content.
public enum PanelLayout: String, Codable, CaseIterable, Sendable, Identifiable {
    case grid, list, large

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .grid: L("Grid")
        case .list: L("List")
        case .large: L("Large")
        }
    }

    public var symbolName: String {
        switch self {
        case .grid: "square.grid.3x3"
        case .list: "list.bullet"
        case .large: "square.grid.2x2"
        }
    }

    /// Maximum number of apps per page and columns.
    public var pageSize: Int {
        switch self {
        case .grid: 15
        case .list: 8
        case .large: 8
        }
    }

    public var maxColumns: Int {
        switch self {
        case .grid: 5
        case .list: 1
        case .large: 4
        }
    }

    /// Number of pages for `count` items (at least 1).
    public func pageCount(for count: Int) -> Int {
        max(1, (count + pageSize - 1) / pageSize)
    }

    /// Item range on the given page; clamped to the last page if out of range.
    public func range(page: Int, count: Int) -> Range<Int> {
        let page = min(max(0, page), pageCount(for: count) - 1)
        let start = page * pageSize
        return start..<min(count, start + pageSize)
    }

    /// Number of columns based on the number of items on the first page.
    public func columns(for count: Int) -> Int {
        let firstPage = min(count, pageSize)
        switch self {
        case .list: return 1
        case .large: return max(1, min(firstPage, maxColumns))
        case .grid: return firstPage <= 5 ? max(firstPage, 1) : firstPage <= 8 ? 4 : 5
        }
    }
}
