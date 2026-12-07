import Foundation

/// Widget kinds that can be shown in the panel. The user adds any of them to any group.
public enum WidgetKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case clock, weather, system, market, agenda

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .clock: L("Clock")
        case .weather: L("Weather")
        case .system: L("System")
        case .market: L("Market")
        case .agenda: L("Calendar and Reminders")
        }
    }

    public var symbolName: String {
        switch self {
        case .clock: "clock"
        case .weather: "cloud.sun"
        case .system: "cpu"
        case .market: "chart.line.uptrend.xyaxis"
        case .agenda: "calendar"
        }
    }
}

/// An item in a group: an app or a widget.
public enum GroupItem: Codable, Hashable, Sendable, Identifiable {
    case app(bundleID: String)
    case widget(WidgetKind)

    public var id: String {
        switch self {
        case .app(let bundleID): "app:\(bundleID)"
        case .widget(let kind): "widget:\(kind.rawValue)"
        }
    }
}

/// A user-created group; shown as a tab in the panel.
public struct DockGroup: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    /// SF Symbols name.
    public var symbol: String
    public var items: [GroupItem]
    /// Panel layout; missing in old records (grid).
    public var layout: PanelLayout?
    /// Theme and glass effect; missing in old records (system).
    public var appearance: GroupAppearance?

    public init(id: UUID = UUID(), name: String, symbol: String = "folder.fill", items: [GroupItem] = [],
                layout: PanelLayout? = nil, appearance: GroupAppearance? = nil) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.items = items
        self.layout = layout
        self.appearance = appearance
    }

    public var effectiveLayout: PanelLayout { layout ?? .grid }

    public var appBundleIDs: [String] {
        items.compactMap { if case .app(let id) = $0 { id } else { nil } }
    }

    public var widgets: [WidgetKind] {
        items.compactMap { if case .widget(let kind) = $0 { kind } else { nil } }
    }

    /// The same item is never added twice.
    public mutating func add(_ item: GroupItem) {
        if !items.contains(item) { items.append(item) }
    }

    /// Inserts apps before the given app (or at the end if absent). Apps already in the group are moved to that position.
    public mutating func insertApps(_ bundleIDs: [String], before target: String? = nil) {
        let incoming = bundleIDs.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            .filter { $0 != target }
        guard !incoming.isEmpty else { return }
        items.removeAll { if case .app(let id) = $0 { incoming.contains(id) } else { false } }
        let newItems = incoming.map { GroupItem.app(bundleID: $0) }
        if let target, let index = items.firstIndex(of: .app(bundleID: target)) {
            items.insert(contentsOf: newItems, at: index)
        } else {
            // Before the widgets, after the last app.
            let lastApp = items.lastIndex { if case .app = $0 { true } else { false } }
            items.insert(contentsOf: newItems, at: lastApp.map { $0 + 1 } ?? 0)
        }
    }

    /// Drag-to-reorder: moves the app to the target app's position.
    /// Moving right lands after the target, moving left lands before it (Finder/Launchpad behavior).
    public mutating func moveApp(_ bundleID: String, to target: String) {
        guard bundleID != target,
              let from = items.firstIndex(of: .app(bundleID: bundleID)),
              let to = items.firstIndex(of: .app(bundleID: target)) else { return }
        let item = items.remove(at: from)
        items.insert(item, at: to)
    }

    public mutating func remove(_ item: GroupItem) {
        items.removeAll { $0 == item }
    }

    /// Moves the item one step up (-1) or down (+1).
    public mutating func move(_ item: GroupItem, by offset: Int) {
        guard let index = items.firstIndex(of: item) else { return }
        let target = index + offset
        guard items.indices.contains(target) else { return }
        items.swapAt(index, target)
    }

    /// Symbols available for the group icon.
    public static let symbolChoices = [
        "folder.fill", "sparkles", "bubble.left.and.bubble.right.fill", "globe", "doc.text.fill",
        "chart.line.uptrend.xyaxis", "play.rectangle.fill", "hammer.fill", "wrench.and.screwdriver.fill",
        "square.grid.2x2.fill", "star.fill", "briefcase.fill", "gamecontroller.fill", "paintbrush.fill",
    ]
}

/// Decodes a stored JSON array item by item: a single corrupt item does not lose the others.
/// If an item cannot be decoded, the raw data is backed up under `<key>.backup` (so it can be recovered before being overwritten).
public enum LossyJSON {
    public static func load<T: Decodable>(_ type: T.Type, key: String, from defaults: UserDefaults) -> [T] {
        guard let data = defaults.data(forKey: key) else { return [] }
        let decoder = JSONDecoder()
        if let all = try? decoder.decode([T].self, from: data) { return all }
        defaults.set(data, forKey: key + ".backup")
        guard let raw = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return [] }
        return raw.compactMap { element in
            guard let item = try? JSONSerialization.data(withJSONObject: element) else { return nil }
            return try? decoder.decode(T.self, from: item)
        }
    }

    /// A record exists but no item can be decoded (corrupt data): no destructive cleanup should happen.
    public static func isUnreadable(key: String, from defaults: UserDefaults, decodedCount: Int) -> Bool {
        decodedCount == 0 && (defaults.data(forKey: key).map { $0.count > 2 } ?? false)
    }
}

/// Persistent storage of groups (UserDefaults, JSON). Default: no groups.
public enum GroupStorage {
    public static let key = "dockGroups"
    public static let selectedKey = "selectedGroupID"

    public static func load(from defaults: UserDefaults) -> [DockGroup] {
        LossyJSON.load(DockGroup.self, key: key, from: defaults)
    }

    public static func save(_ groups: [DockGroup], to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(groups) else { return }
        defaults.set(data, forKey: key)
    }
}
