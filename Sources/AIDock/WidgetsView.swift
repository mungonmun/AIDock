import AIDockCore
import AppKit
import SwiftUI

/// Widgets added to a group, in the order they were added, in a two-column grid. The calendar card spans two columns.
struct WidgetCards: View {
    let kinds: [WidgetKind]
    let store: WidgetStore
    var options: WidgetOptions = WidgetOptions.load(from: .standard)

    /// Split into rows: the wide card on its own, the others in pairs.
    private var rows: [[WidgetKind]] {
        var rows: [[WidgetKind]] = []
        var pending: [WidgetKind] = []
        for kind in kinds {
            if kind == .agenda {
                if !pending.isEmpty { rows.append(pending); pending = [] }
                rows.append([kind])
            } else {
                pending.append(kind)
                if pending.count == 2 { rows.append(pending); pending = [] }
            }
        }
        if !pending.isEmpty { rows.append(pending) }
        return rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(rows.indices, id: \.self) { i in
                HStack(spacing: 8) {
                    ForEach(rows[i]) { kind in
                        card(kind)
                            .environment(\.widgetOptions, options)
                            .environment(\.widgetCardStyle, options.cardStyle(for: kind))
                    }
                }
            }
        }
    }

    @ViewBuilder private func card(_ kind: WidgetKind) -> some View {
        switch kind {
        case .clock: ClockCard(now: store.now)
        case .weather: WeatherCard(weather: store.weather, error: store.weatherError)
        case .system: SystemCard(stats: store.system)
        case .market: MarketCard(quotes: store.quotes, error: store.marketError)
        case .agenda: AgendaCard(events: store.events, reminders: store.reminders, status: store.calendarStatus, now: store.now)
        }
    }
}

private struct WidgetOptionsKey: EnvironmentKey {
    static let defaultValue = WidgetOptions()
}

private struct WidgetCardStyleKey: EnvironmentKey {
    static let defaultValue = WidgetCardStyle.automatic
}

extension EnvironmentValues {
    var widgetOptions: WidgetOptions {
        get { self[WidgetOptionsKey.self] }
        set { self[WidgetOptionsKey.self] = newValue }
    }

    var widgetCardStyle: WidgetCardStyle {
        get { self[WidgetCardStyleKey.self] }
        set { self[WidgetCardStyleKey.self] = newValue }
    }
}

private struct Card<Content: View>: View {
    let title: String
    let symbol: String
    var width: CGFloat = 220
    var height: CGFloat = 160
    @ViewBuilder let content: Content
    @Environment(\.widgetCardStyle) private var style
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            content
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(width: width, height: height, alignment: .topLeading)
        .background(background)
        .environment(\.colorScheme, contentScheme)
    }

    /// On a colored card, text is light or dark to match the theme.
    private var contentScheme: ColorScheme {
        if case .theme(let id) = style, !PanelTheme.preset(id).isSystem {
            return PanelTheme.preset(id).isDark ? .dark : .light
        }
        return scheme
    }

    @ViewBuilder private var background: some View {
        switch style {
        case .automatic:
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06))
        case .clear:
            RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.10))
        case .theme(let id):
            let theme = PanelTheme.preset(id)
            if let top = theme.topColor, let bottom = theme.bottomColor {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(LinearGradient(colors: [Color(hex: top) ?? .gray, Color(hex: bottom) ?? .gray],
                                         startPoint: .top, endPoint: .bottom))
            } else {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.regularMaterial)
            }
        }
    }
}

private struct ClockCard: View {
    let now: Date
    @Environment(\.widgetOptions) private var options

    private func format(_ date: Date, zone: TimeZone? = nil, seconds: Bool) -> String {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.dateFormat = options.clock24h ? (seconds ? "HH:mm:ss" : "HH:mm") : (seconds ? "h:mm:ss a" : "h:mm a")
        if let zone { formatter.timeZone = zone }
        return formatter.string(from: date)
    }

    var body: some View {
        Card(title: L("Clock"), symbol: "clock") {
            Text(format(now, seconds: options.clockShowSeconds))
                .font(.system(size: 30, weight: .semibold, design: .rounded))
                .monospacedDigit()
            if options.clockShowDate {
            Text(now.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                .font(.system(size: 10)).foregroundStyle(.secondary)
            }
            ForEach(options.clockShowWorld ? Array(AppSettings.list(AppSettings.shared.string(forKey: AppSettings.SharedKey.worldClocks)).prefix(3)) : [], id: \.self) { id in
                if let zone = TimeZone(identifier: id) {
                    HStack {
                        Text(id.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? id)
                        Spacer()
                        Text(format(now, zone: zone, seconds: false)).monospacedDigit()
                    }
                    .font(.system(size: 10))
                }
            }
        }
    }

    static func time(_ date: Date, _ zone: TimeZone) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = zone
        return date.formatted(style)
    }
}

private struct WeatherCard: View {
    let weather: WeatherInfo?
    let error: String?
    @Environment(\.widgetOptions) private var options

    var body: some View {
        Card(title: weather?.city ?? L("Weather"), symbol: "cloud.sun") {
            if let weather {
                HStack(spacing: 10) {
                    Image(systemName: WeatherCode.symbol(weather.code))
                        .symbolRenderingMode(.multicolor)
                        .font(.system(size: 32))
                    Text("\(options.temperature(weather.temperature))°")
                        .font(.system(size: 30, weight: .semibold, design: .rounded))
                }
                if options.weatherShowCondition {
                    Text(WeatherCode.text(weather.code)).font(.system(size: 11))
                }
                if options.weatherShowDetails {
                    Text([weather.humidity.map { L("Humidity %ld%%", Int($0)) }, weather.wind.map { L("Wind %ld km/h", Int($0)) }]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
                if options.weatherShowHighLow {
                Text(L("High %ld° · Low %ld°", options.temperature(weather.high), options.temperature(weather.low)))
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                }
            } else {
                Text(error ?? L("Loading…")).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }
}

private struct SystemCard: View {
    let stats: SystemStats
    @Environment(\.widgetOptions) private var options

    var body: some View {
        Card(title: L("System"), symbol: "cpu") {
            if options.systemShowCPU {
                Meter(label: "CPU", value: stats.cpu, text: L("%ld%%", Int((stats.cpu * 100).rounded())))
            }
            if options.systemShowMemory {
            Meter(label: L("Memory"),
                  value: stats.memoryTotal > 0 ? stats.memoryUsed / stats.memoryTotal : 0,
                  text: "\(Self.gb(stats.memoryUsed)) / \(Self.gb(stats.memoryTotal))")
            }
            if options.systemShowBattery, let battery = stats.batteryPercent {
                Meter(label: stats.isCharging ? L("Battery") + " ⚡︎" : L("Battery"), value: Double(battery) / 100, text: L("%ld%%", battery),
                      inverted: true)
            }
            if options.systemShowDisk, let free = stats.diskFree {
                Text(L("Free disk: %@", Self.gb(free))).font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
    }

    static func gb(_ bytes: Double) -> String {
        String(format: "%.1f GB", bytes / 1_073_741_824)
    }
}

private struct Meter: View {
    let label: String
    let value: Double
    let text: String
    /// For measurements where a high value is good, such as battery.
    var inverted = false

    private var color: Color {
        let v = inverted ? 1 - value : value
        return v > 0.85 ? .red : v > 0.65 ? .orange : .green
    }

    var body: some View {
        VStack(spacing: 2) {
            HStack {
                Text(label)
                Spacer()
                Text(text).monospacedDigit()
            }
            .font(.system(size: 10))
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.12))
                    Capsule().fill(color).frame(width: max(3, proxy.size.width * min(1, max(0, value))))
                }
            }
            .frame(height: 4)
        }
    }
}

private struct MarketCard: View {
    let quotes: [Quote]
    let error: String?
    @Environment(\.widgetOptions) private var options

    var body: some View {
        Card(title: L("Markets"), symbol: "chart.line.uptrend.xyaxis") {
            if quotes.isEmpty {
                Text(error ?? L("Loading…")).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            ForEach(quotes.prefix(options.marketMaxRows)) { quote in
                HStack(spacing: 4) {
                    Text(quote.label).lineLimit(1)
                    Spacer()
                    Text(Self.price(quote)).monospacedDigit()
                    if options.marketShowChange, let change = quote.changePercent {
                        Text(String(format: "%+.1f%%", change))
                            .monospacedDigit()
                            .foregroundStyle(change >= 0 ? .green : .red)
                            .frame(width: 44, alignment: .trailing)
                    }
                }
                .font(.system(size: 10))
            }
            if !quotes.isEmpty, let error {
                Text(error).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    static func price(_ quote: Quote) -> String {
        let digits = quote.price >= 1000 ? 0 : quote.price >= 1 ? 2 : 4
        return quote.price.formatted(.number.precision(.fractionLength(digits))) + " " + quote.currency
    }
}

private struct AgendaCard: View {
    let events: [CalendarItem]
    let reminders: [CalendarItem]
    let status: String?
    let now: Date
    @Environment(\.widgetOptions) private var options

    var body: some View {
        Card(title: L("Calendar and Reminders"), symbol: "calendar", width: 448, height: 118) {
            if let status {
                HStack {
                    Text(status).font(.system(size: 11)).foregroundStyle(.orange)
                    Button(L("System Settings")) {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
                    }
                    .controlSize(.small)
                }
            } else {
                HStack(alignment: .top, spacing: 16) {
                    column(title: L("Up next"), items: Array(events.prefix(options.agendaEventCount)), empty: L("No events")) { item in
                        item.isAllDay ? L("All day") : item.date.map { relative($0) } ?? ""
                    }
                    if options.agendaShowReminders {
                        column(title: L("Today"), items: reminders, empty: L("No reminders")) { item in
                            item.date.map { $0.formatted(date: .omitted, time: .shortened) } ?? ""
                        }
                    }
                }
            }
        }
    }

    private func relative(_ date: Date) -> String {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) { return time }
        if calendar.isDateInTomorrow(date) { return L("Tomorrow %@", time) }
        return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    private func column(title: String, items: [CalendarItem], empty: String,
                        trailing: @escaping (CalendarItem) -> String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            if items.isEmpty {
                Text(empty).font(.system(size: 10)).foregroundStyle(.secondary)
            }
            ForEach(items.prefix(6)) { item in
                HStack(spacing: 5) {
                    Circle().fill(item.colorHex.flatMap(Color.init(hex:)) ?? .accentColor).frame(width: 5, height: 5)
                    Text(item.title).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(trailing(item)).foregroundStyle(.secondary).monospacedDigit()
                }
                .font(.system(size: 10))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension Color {
    init?(hex: String) {
        guard hex.count == 6, let value = Int(hex, radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }
}
