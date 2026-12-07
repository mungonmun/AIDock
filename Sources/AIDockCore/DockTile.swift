import Foundation

/// Content kind of a Dock icon.
public enum IconKind: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Colored background + SF Symbol.
    case symbol
    /// Icons of the first four apps in the group (like a folder).
    case appGrid
    /// Emoji or short text.
    case text
    /// The widget's live data (time, temperature, CPU, price, next event).
    case live
    /// AI usage ring (main AIDock icon only).
    case usageRing

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .symbol: L("Symbol")
        case .appGrid: L("Apps")
        case .text: L("Emoji / Text")
        case .live: L("Live")
        case .usageRing: L("Usage Ring")
        }
    }
}

/// Design of a Dock icon. Colors are "RRGGBB" hex.
public struct IconStyle: Codable, Hashable, Sendable {
    public var kind: IconKind
    public var topColor: String
    public var bottomColor: String
    /// When off, only `topColor` is used.
    public var gradient: Bool
    public var symbol: String
    public var glyphColor: String
    public var text: String
    /// Corner rounding, relative to the side length (0 = square, 0.5 = circle).
    public var cornerRadius: Double

    public init(kind: IconKind = .symbol, topColor: String = "8B5CF6", bottomColor: String = "4C1D95",
                gradient: Bool = true, symbol: String = "folder.fill", glyphColor: String = "FFFFFF",
                text: String = "", cornerRadius: Double = 0.22) {
        self.kind = kind
        self.topColor = topColor
        self.bottomColor = bottomColor
        self.gradient = gradient
        self.symbol = symbol
        self.glyphColor = glyphColor
        self.text = text
        self.cornerRadius = cornerRadius
    }

    /// Preset color pairs (top, bottom).
    public static let palettes: [(String, String)] = [
        ("8B5CF6", "4C1D95"), ("3B82F6", "1E3A8A"), ("22C55E", "14532D"), ("F59E0B", "B45309"),
        ("EF4444", "7F1D1D"), ("EC4899", "831843"), ("14B8A6", "134E4A"), ("64748B", "1E293B"),
        ("2A2D36", "0B0C10"), ("F5F5F4", "D6D3D1"),
    ]

    public static func defaultFor(group: DockGroup) -> IconStyle {
        let palette = palettes[abs(group.id.hashValue) % palettes.count]
        return IconStyle(kind: .symbol, topColor: palette.0, bottomColor: palette.1, symbol: group.symbol)
    }

    public static func defaultFor(widget: WidgetKind) -> IconStyle {
        IconStyle(kind: .live, topColor: "2A2D36", bottomColor: "0B0C10", symbol: widget.symbolName)
    }

    /// Default for the main AIDock icon: a grid symbol on a graphite background.
    public static let mainDefault = IconStyle(kind: .symbol, topColor: "566070", bottomColor: "1F2937",
                                              symbol: "square.grid.2x2.fill", cornerRadius: 0.22)
}

/// What an item added to the Dock shows.
public enum TileTarget: Codable, Hashable, Sendable {
    case group(UUID)
    case widget(WidgetKind)
    /// Smart stack: the icon rotates between widgets, the panel shows all of them.
    case stack([WidgetKind])

    /// Widgets in the target (empty for a group).
    public var widgetKinds: [WidgetKind] {
        switch self {
        case .group: []
        case .widget(let kind): [kind]
        case .stack(let kinds): kinds
        }
    }

    /// Target from a widget list: one widget → widget, several → stack. nil if empty.
    public static func widgets(_ kinds: [WidgetKind]) -> TileTarget? {
        let unique = kinds.reduce(into: [WidgetKind]()) { if !$0.contains($1) { $0.append($1) } }
        switch unique.count {
        case 0: return nil
        case 1: return .widget(unique[0])
        default: return .stack(unique)
        }
    }
}

/// Which widget the stack icon shows. Based on the clock, so it stays consistent across restarts.
public enum StackRotation {
    public static let intervals: [Double] = [5, 10, 20, 60]
    public static let defaultInterval: Double = 10

    public static func index(at date: Date, interval: Double, count: Int) -> Int {
        guard count > 1, interval > 0 else { return 0 }
        return Int(date.timeIntervalSince1970 / interval) % count
    }
}

/// A group or widget added to the Dock. Each one is a separate icon in the Dock.
public struct DockTileItem: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var target: TileTarget
    /// Name shown in the Dock.
    public var name: String
    public var icon: IconStyle
    /// Rotation interval of the stack (seconds); missing in old records.
    public var stackInterval: Double?

    public init(id: UUID = UUID(), target: TileTarget, name: String, icon: IconStyle, stackInterval: Double? = nil) {
        self.id = id
        self.target = target
        self.name = name
        self.icon = icon
        self.stackInterval = stackInterval
    }

    public var effectiveStackInterval: Double { stackInterval ?? StackRotation.defaultInterval }

    /// Widget to show on the icon right now (rotates in a stack).
    public func currentWidget(at date: Date) -> WidgetKind? {
        let kinds = target.widgetKinds
        guard !kinds.isEmpty else { return nil }
        return kinds[StackRotation.index(at: date, interval: effectiveStackInterval, count: kinds.count)]
    }

    /// Helper bundle ID: under the main ID, derived from the item ID.
    public var helperBundleID: String {
        "com.local.aidock.tile." + id.uuidString.prefix(8).lowercased()
    }

    /// Name that is safe as a file name ("/" and ":" removed; "AIDock Item" if empty).
    public var fileSafeName: String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? L("AIDock Item") : cleaned
    }
}

public enum TileStorage {
    public static let key = "dockTiles"
    public static let mainIconKey = "mainIcon"
    public static let showMainKey = "showMainInDock"

    public static func load(from defaults: UserDefaults) -> [DockTileItem] {
        LossyJSON.load(DockTileItem.self, key: key, from: defaults)
    }

    /// The record has data but cannot be read: deleting helper bundles is not safe.
    public static func isUnreadable(in defaults: UserDefaults) -> Bool {
        LossyJSON.isUnreadable(key: key, from: defaults, decodedCount: load(from: defaults).count)
    }

    public static func save(_ tiles: [DockTileItem], to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(tiles) else { return }
        defaults.set(data, forKey: key)
    }

    /// The usage ring was removed: if an old record selected the ring, fall back to the default icon.
    public static func mainIcon(in defaults: UserDefaults) -> IconStyle {
        guard let data = defaults.data(forKey: mainIconKey),
              let style = try? JSONDecoder().decode(IconStyle.self, from: data),
              style.kind != .usageRing
        else { return .mainDefault }
        return style
    }

    public static func setMainIcon(_ style: IconStyle, in defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(style) else { return }
        defaults.set(data, forKey: mainIconKey)
    }

    /// The main icon is in the Dock by default.
    public static func showMain(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: showMainKey) as? Bool ?? true
    }

    /// The group's Dock item (if any).
    public static func tile(forGroup id: UUID, in tiles: [DockTileItem]) -> DockTileItem? {
        tile(for: .group(id), in: tiles)
    }

    /// Whether the Dock already has an item for the given target.
    public static func tile(for target: TileTarget, in tiles: [DockTileItem]) -> DockTileItem? {
        tiles.first { $0.target == target }
    }
}
