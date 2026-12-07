import Foundation

/// Converts old "widget item" and "stack" Dock items into groups: every Dock item now shows a group.
public enum TileMigration {
    public static func migrate(tiles: [DockTileItem], groups: [DockGroup])
        -> (tiles: [DockTileItem], groups: [DockGroup], changed: Bool) {
        var tiles = tiles, groups = groups, changed = false
        for index in tiles.indices {
            if case .group = tiles[index].target { continue }
            let kinds = tiles[index].target.widgetKinds
            let group = DockGroup(name: tiles[index].name,
                                  symbol: kinds.first?.symbolName ?? "square.stack.3d.up.fill",
                                  items: kinds.map { .widget($0) })
            groups.append(group)
            tiles[index].target = .group(group.id)
            tiles[index].icon.kind = .live
            changed = true
        }
        return (tiles, groups, changed)
    }
}

extension DockTileItem {
    /// Widget to show on the group's live icon right now (rotates by time if there are several).
    public func liveWidget(in group: DockGroup?, at date: Date) -> (kind: WidgetKind, index: Int, count: Int)? {
        guard let kinds = group?.widgets, !kinds.isEmpty else { return nil }
        let index = StackRotation.index(at: date, interval: effectiveStackInterval, count: kinds.count)
        return (kinds[index], index, kinds.count)
    }
}
