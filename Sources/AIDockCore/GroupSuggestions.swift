import Foundation

/// Automatic group suggestion from installed apps (one per category).
public struct GroupSuggestion: Sendable, Hashable, Identifiable {
    public let category: AppCategory
    public let bundleIDs: [String]

    public var id: String { category.rawValue }
    public var name: String { category.title }
    public var symbol: String { category.symbolName }

    /// Suggested theme: a color that fits the category.
    public var themeID: String {
        switch category {
        case .ai: "violet"
        case .messages: "forest"
        case .browsers: "ocean"
        case .productivity: "sand"
        case .finance: "midnight"
        case .media: "sunset"
        case .development: "graphite"
        case .utilities: "night"
        }
    }

    /// Group from the suggestion.
    public func makeGroup() -> DockGroup {
        DockGroup(name: name, symbol: symbol, items: bundleIDs.map { .app(bundleID: $0) },
                  appearance: GroupAppearance(themeID: themeID, glass: 0.35))
    }
}

public enum GroupSuggestions {
    /// Categories with at least two apps; categories where more than half of the apps are already in a group,
    /// or that already have a group with the same name, are not suggested. Utilities is not suggested because it is too crowded.
    public static func make(apps: [AppDescriptor], groups: [DockGroup], limit: Int = 12) -> [GroupSuggestion] {
        let grouped = Set(groups.flatMap(\.appBundleIDs))
        let names = Set(groups.map { $0.name.lowercased() })
        return AppCategory.allCases.compactMap { category in
            guard category != .utilities, !names.contains(category.title.lowercased()) else { return nil }
            let ids = Categorizer.apps(in: category, from: apps).map(\.bundleID)
            guard ids.count >= 2 else { return nil }
            let alreadyGrouped = ids.filter(grouped.contains).count
            guard alreadyGrouped * 2 <= ids.count else { return nil }
            return GroupSuggestion(category: category, bundleIDs: Array(ids.filter { !grouped.contains($0) }.prefix(limit)))
        }
        .filter { $0.bundleIDs.count >= 2 }
    }
}

extension DockGroup {
    /// Moves any item (app or widget) to the target item's position.
    public mutating func moveItem(_ item: GroupItem, to target: GroupItem) {
        guard item != target, let from = items.firstIndex(of: item), let to = items.firstIndex(of: target) else { return }
        let moved = items.remove(at: from)
        items.insert(moved, at: to)
    }
}
