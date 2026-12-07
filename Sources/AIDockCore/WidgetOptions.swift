import Foundation

/// Background of a widget card.
public enum WidgetCardStyle: Codable, Hashable, Sendable {
    /// Light background matching the panel's theme (default).
    case automatic
    /// Card filled with a theme color.
    case theme(String)
    /// No background.
    case clear
}

/// Design and content options for widgets. Fields missing in old records get the default.
public struct WidgetOptions: Codable, Hashable, Sendable {
    public var cardStyles: [String: WidgetCardStyle] = [:]

    // Clock
    public var clock24h = true
    public var clockShowSeconds = false
    public var clockShowDate = true
    public var clockShowWorld = true

    // Weather
    public var weatherFahrenheit = false
    public var weatherShowHighLow = true
    public var weatherShowCondition = true
    public var weatherShowDetails = false

    // System
    public var systemShowCPU = true
    public var systemShowMemory = true
    public var systemShowBattery = true
    public var systemShowDisk = true

    // Market
    public var marketShowChange = true
    public var marketMaxRows = 6

    // Calendar
    public var agendaEventCount = 4
    public var agendaShowReminders = true

    public init() {}

    public func cardStyle(for kind: WidgetKind) -> WidgetCardStyle {
        cardStyles[kind.rawValue] ?? .automatic
    }

    public mutating func setCardStyle(_ style: WidgetCardStyle, for kind: WidgetKind) {
        cardStyles[kind.rawValue] = style == .automatic ? nil : style
    }

    /// The Celsius value in the selected unit.
    public func temperature(_ celsius: Double) -> Int {
        Int((weatherFahrenheit ? celsius * 9 / 5 + 32 : celsius).rounded())
    }

    public static let key = "widgetOptions"

    public static func load(from defaults: UserDefaults) -> WidgetOptions {
        guard let data = defaults.data(forKey: key) else { return WidgetOptions() }
        return (try? JSONDecoder().decode(WidgetOptions.self, from: data)) ?? WidgetOptions()
    }

    public func save(to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key)
    }

    // Decoding that tolerates missing fields.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WidgetOptions()
        func v<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: key)) ?? nil ?? fallback }
        cardStyles = v(.cardStyles, d.cardStyles)
        clock24h = v(.clock24h, d.clock24h)
        clockShowSeconds = v(.clockShowSeconds, d.clockShowSeconds)
        clockShowDate = v(.clockShowDate, d.clockShowDate)
        clockShowWorld = v(.clockShowWorld, d.clockShowWorld)
        weatherFahrenheit = v(.weatherFahrenheit, d.weatherFahrenheit)
        weatherShowHighLow = v(.weatherShowHighLow, d.weatherShowHighLow)
        weatherShowCondition = v(.weatherShowCondition, d.weatherShowCondition)
        weatherShowDetails = v(.weatherShowDetails, d.weatherShowDetails)
        systemShowCPU = v(.systemShowCPU, d.systemShowCPU)
        systemShowMemory = v(.systemShowMemory, d.systemShowMemory)
        systemShowBattery = v(.systemShowBattery, d.systemShowBattery)
        systemShowDisk = v(.systemShowDisk, d.systemShowDisk)
        marketShowChange = v(.marketShowChange, d.marketShowChange)
        marketMaxRows = v(.marketMaxRows, d.marketMaxRows)
        agendaEventCount = v(.agendaEventCount, d.agendaEventCount)
        agendaShowReminders = v(.agendaShowReminders, d.agendaShowReminders)
    }

    private enum CodingKeys: String, CodingKey {
        case cardStyles, clock24h, clockShowSeconds, clockShowDate, clockShowWorld
        case weatherFahrenheit, weatherShowHighLow, weatherShowCondition, weatherShowDetails
        case systemShowCPU, systemShowMemory, systemShowBattery, systemShowDisk
        case marketShowChange, marketMaxRows, agendaEventCount, agendaShowReminders
    }
}
