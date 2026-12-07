import Foundation

/// Category suggested by automatic classification. Only used as a suggestion and filter when adding
/// apps in Settings; the user creates groups themselves.
public enum AppCategory: String, CaseIterable, Codable, Sendable, Identifiable {
    case ai, messages, browsers, productivity, finance, media, development, utilities

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .ai: L("AI")
        case .messages: L("Messages")
        case .browsers: L("Browsers")
        case .productivity: L("Productivity")
        case .finance: L("Finance")
        case .media: L("Media")
        case .development: L("Development")
        case .utilities: L("Utilities")
        }
    }

    public var symbolName: String {
        switch self {
        case .ai: "sparkles"
        case .messages: "bubble.left.and.bubble.right.fill"
        case .browsers: "globe"
        case .productivity: "doc.text.fill"
        case .finance: "chart.line.uptrend.xyaxis"
        case .media: "play.rectangle.fill"
        case .development: "hammer.fill"
        case .utilities: "wrench.and.screwdriver.fill"
        }
    }
}
