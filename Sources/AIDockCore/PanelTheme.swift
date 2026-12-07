import Foundation

/// Preset theme for the panel and the group's Dock icon. Colors are "RRGGBB".
public struct PanelTheme: Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    /// nil: system material, no color (follows the macOS appearance).
    public let topColor: String?
    public let bottomColor: String?
    /// Dark background: light text.
    public let isDark: Bool

    public var isSystem: Bool { topColor == nil }

    /// Symbol/text color on the Dock icon.
    public var glyphColor: String { isDark ? "FFFFFF" : "1F2937" }

    public static let system = PanelTheme(id: "system", name: L("System"), topColor: nil, bottomColor: nil, isDark: false)

    public static let presets: [PanelTheme] = [
        system,
        PanelTheme(id: "night", name: L("Night"), topColor: "2A2A2E", bottomColor: "0E0E10", isDark: true),
        PanelTheme(id: "paper", name: L("Paper"), topColor: "FBFAF6", bottomColor: "ECE9E1", isDark: false),
        PanelTheme(id: "violet", name: L("Violet"), topColor: "7C5CFF", bottomColor: "3B1F9E", isDark: true),
        PanelTheme(id: "ocean", name: L("Ocean"), topColor: "2196F3", bottomColor: "0D3B66", isDark: true),
        PanelTheme(id: "forest", name: L("Forest"), topColor: "3F8F47", bottomColor: "123A1B", isDark: true),
        PanelTheme(id: "sunset", name: L("Sunset"), topColor: "FF8A4C", bottomColor: "C2185B", isDark: true),
        PanelTheme(id: "rose", name: L("Rose"), topColor: "FAD1DE", bottomColor: "F29AB8", isDark: false),
        PanelTheme(id: "mint", name: L("Mint"), topColor: "C8F5E8", bottomColor: "7FD8BE", isDark: false),
        PanelTheme(id: "sand", name: L("Sand"), topColor: "F5E8CC", bottomColor: "D9BF8C", isDark: false),
        PanelTheme(id: "graphite", name: L("Graphite"), topColor: "566070", bottomColor: "1F2937", isDark: true),
        PanelTheme(id: "midnight", name: L("Midnight"), topColor: "3B3A8F", bottomColor: "0F172A", isDark: true),
    ]

    public static func preset(_ id: String?) -> PanelTheme {
        presets.first { $0.id == id } ?? system
    }
}

/// A group's appearance: theme and glass effect.
public struct GroupAppearance: Codable, Hashable, Sendable {
    public var themeID: String
    /// 0 = opaque color, 1 = fully glass (system material only).
    public var glass: Double

    public init(themeID: String = PanelTheme.system.id, glass: Double = 0.35) {
        self.themeID = themeID
        self.glass = glass
    }

    public var theme: PanelTheme { PanelTheme.preset(themeID) }

    /// Opacity of the color layer; the system theme has no color.
    public var tintOpacity: Double {
        theme.isSystem ? 0 : (1 - min(1, max(0, glass))) * 0.95
    }

    public static let `default` = GroupAppearance()
}

extension DockGroup {
    public var effectiveAppearance: GroupAppearance { appearance ?? .default }
}

extension IconStyle {
    /// Applies the theme's colors to the icon; kind and symbol are kept. Unchanged for the system theme.
    public func matching(_ theme: PanelTheme) -> IconStyle {
        guard let top = theme.topColor, let bottom = theme.bottomColor else { return self }
        var style = self
        style.topColor = top
        style.bottomColor = bottom
        style.gradient = true
        style.glyphColor = theme.glyphColor
        return style
    }
}
